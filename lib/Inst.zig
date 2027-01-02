const std = @import("std");
const exported = @import("exported.zig");
const tag = @import("tag.zig");
const core = @import("core.zig");
const Context = @import("Context.zig");
const Refinements = @import("Refinements.zig");
const Refinement = Refinements.Refinement;
const Analyte = @import("Analyte.zig");
const gates = @import("analysis/gates.zig");
pub const Gid = Refinements.Gid;
pub const State = @import("lib.zig").State;

const Inst = @This();

/// GID into the Refinements entity table, or null if not yet initialized.
refinement: ?Gid = null,

/// The tag that created this instruction, stored for path building at error time.
/// Used by Context.buildPathName to walk the instruction chain statelessly.
inst_tag: ?tag.AnyTag = null,
/// The optional that `remap` returned. Its branches copy what they take out of it, so nothing frees this one.
is_remap_result: bool = false,

/// Root variable name ID, set by dbg_var_ptr or load lookahead (name_id from dbg_var_val).
/// Separate from inst_tag because dbg_var_ptr names a different instruction.
/// Resolved via ctx.getName() at error time.
name_id: ?u32 = null,

/// Get this instruction's Refinement. Crashes if not initialized.
pub fn get(self: *Inst, refinements: *Refinements) *Refinement {
    return refinements.at(self.refinement.?);
}

pub fn apply(state: State, index: usize, any_tag: tag.AnyTag) !void {
    state.results[index].inst_tag = any_tag;
    switch (any_tag) {
        inline else => |t| try t.apply(state, index),
    }
    try tag.splatAfterApply(state, index, any_tag);
}

/// Indirect call reference - contains the instruction index of the fnptr
pub const IndirectCall = struct {
    inst: usize,
};

/// Convert a slice of Src to a slice of Gid for function arguments.
/// This is needed because FnInterpreter uses []const Gid for args.
/// Uses ctx.allocator which is cleaned up after analysis completes.
fn srcSliceToGidSlice(state: State, args: []const tag.Src) ![]const Gid {
    const allocator = state.ctx.allocator;
    const gids = allocator.alloc(Gid, args.len) catch @panic("out of memory");

    for (args, 0..) |arg, i| {
        gids[i] = switch (arg) {
            .inst => |idx| state.results[idx].refinement orelse {
                std.debug.panic("srcSliceToGidSlice: instruction {} has no refinement", .{idx});
            },
            .interned => |interned| blk: {
                if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                    // For allocators: global_map stores pointer -> allocator
                    // We need the allocator itself, not the pointer
                    if (interned.ty == .allocator) {
                        const ref = state.refinements.at(global_gid);
                        if (ref.* == .pointer) {
                            break :blk ref.pointer.info.to;
                        }
                    }
                    break :blk global_gid;
                }
                // Not a tracked global - create refinement from type
                // Mark as global (interned/comptime values point to const memory)
                const ref = try tag.typeToRefinement(interned.ty, state.refinements);
                const gid = try state.refinements.appendEntity(ref);
                tag.splatInitInternedValue(state.refinements, gid, interned.ty);
                break :blk gid;
            },
            .fnptr => |choices| blk: {
                // Deep copy choices since fnptr provides compile-time slice
                const owned_choices = try allocator.dupe(tag.FnInterpreter, choices);
                const gid = try state.refinements.appendEntity(.{ .fnptr = .{ .choices = owned_choices } });
                tag.splatInitInterned(state.refinements, gid);
                break :blk gid;
            },
        };
    }

    return gids;
}

/// The entity of an operand. A constant that isn't a tracked global gets a new one, made from its type.
pub fn srcToGid(state: State, src: tag.Src) !Gid {
    return switch (src) {
        .inst => |idx| state.results[idx].refinement orelse {
            std.debug.panic("srcToGid: instruction {} has no refinement", .{idx});
        },
        .interned => |interned| blk: {
            if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                break :blk global_gid;
            }
            const ref = try tag.typeToRefinement(interned.ty, state.refinements);
            const gid = try state.refinements.appendEntity(ref);
            tag.splatInitInternedValue(state.refinements, gid, interned.ty);
            break :blk gid;
        },
        .fnptr => |choices| blk: {
            const owned_choices = try state.ctx.allocator.dupe(tag.FnInterpreter, choices);
            const gid = try state.refinements.appendEntity(.{ .fnptr = .{ .choices = owned_choices } });
            tag.splatInitInterned(state.refinements, gid);
            break :blk gid;
        },
    };
}

fn initRemapReturnSlot(state: State, index: usize, args: []const tag.Src, return_type: tag.Type) !void {
    if (args.len >= 2) {
        const old_slice_gid = try srcToGid(state, args[1]);
        const old_slice_ref = state.refinements.at(old_slice_gid);

        if (old_slice_ref.* == .pointer) {
            const payload_gid = try state.refinements.valueCopy(old_slice_gid);
            const result_gid = try state.refinements.appendEntity(.{ .optional = .{ .to = payload_gid } });
            state.results[index].refinement = result_gid;
            return;
        }
    }

    // Fall through: no valid source slice - create fresh return slot
    const return_ref = try tag.typeToRefinement(return_type, state.refinements);
    state.results[index].refinement = try state.refinements.appendEntity(return_ref);
}

pub fn call(state: State, index: usize, called: anytype, return_type: tag.Type, args: []const tag.Src, fqn: []const u8) !void {
    const caller_whole = state.ctx.whole_args;
    const passed_whole = state.ctx.passed_whole;
    state.ctx.passed_whole = .empty;
    defer state.ctx.whole_args = caller_whole;

    if (gates.isAllocatorRemap(fqn)) {
        try initRemapReturnSlot(state, index, args, return_type);
    } else {
        // Create typed return slot for the call result
        const return_ref = try tag.typeToRefinement(return_type, state.refinements);
        const return_slot = try state.refinements.appendEntity(return_ref);
        state.results[index].refinement = return_slot;
    }

    const return_slot = state.results[index].refinement.?;

    // Initialize the return slot with stack memory_safety.
    // The callee may return a different GID (not using return_slot), leaving
    // the original return_slot entities orphaned but still in the table.
    // They need valid memory_safety so testValid doesn't fail on them.
    tag.splatInitCallReturnSlot(state.refinements, return_slot, state.ctx);

    if (gates.isMemAsBytes(fqn)) {
        try rewriteMemAsBytesResult(state, index, args);
    }

    // Dispatch to analysis modules' runtime call filters
    // If any module intercepts (returns true), skip normal function execution
    if (try splatCall(state, index, return_type, args, fqn)) {
        for (args) |arg| {
            if (arg != .inst) continue; // a constant
            try tag.splatCallNotFollowed(state.refinements, state.results[arg.inst].refinement orelse continue); // has no value
        }
        return;
    }

    // Convert args from Src to Gid (FnInterpreter uses []const Gid)
    const arg_gids = try srcSliceToGidSlice(state, args);
    defer state.ctx.allocator.free(arg_gids);

    if (state.ctx.exported != null and gates.isExtern(fqn) and try exported.externCall(state, index, return_type, arg_gids)) return;

    // Blocks are numbered per function, so a break in the callee must not find the loops of its callers.
    const caller_loops = state.ctx.loop_stack;
    state.ctx.loop_stack = .empty;
    defer {
        // Only a callee that failed leaves loops behind
        for (state.ctx.loop_stack.items) |*frame| frame.deinit(state.ctx.allocator);
        state.ctx.loop_stack.deinit(state.ctx.allocator);
        state.ctx.loop_stack = caller_loops;
    }

    const caller_blocks = state.ctx.block_stack;
    state.ctx.block_stack = .empty;
    defer {
        for (state.ctx.block_stack.items) |*frame| frame.deinit(state.ctx.allocator);
        state.ctx.block_stack.deinit(state.ctx.allocator);
        state.ctx.block_stack = caller_blocks;
    }

    // The same goes for the current runs of counted loops
    const caller_runs = state.refinements.counted_runs;
    state.refinements.counted_runs = .empty;
    defer {
        state.refinements.counted_runs.deinit(state.refinements.list.allocator);
        state.refinements.counted_runs = caller_runs;
    }

    state.ctx.whole_args = passed_whole;

    // Handle indirect calls through function pointers
    if (@TypeOf(called) == IndirectCall) {
        // Get the fnptr refinement to access possible function targets
        const fnptr_gid = state.results[called.inst].refinement orelse return;
        // The refinement can move during the calls
        const choices = state.refinements.at(fnptr_gid).fnptr.choices;

        // Call ALL possible target functions to get conservative analysis
        const saved_base_line = state.ctx.base_line;
        var any_followed = choices.len == 0;
        for (choices) |func| {
            if (recursesTooDeep(state.ctx, func)) continue; // the path with this target ends
            any_followed = true;
            try startCall(state.ctx, func);
            _ = try func(@ptrCast(state.ctx), @ptrCast(state.refinements), return_slot, arg_gids);
            endCall(state, index, fqn);
            // Only one of them really runs
            if (choices.len > 1) tag.splatForgetValues(state.refinements);
        }
        // It can be any function
        if (choices.len == 0) tag.splatForgetValues(state.refinements);
        if (!any_followed) state.results[index].refinement = try state.refinements.appendEntity(.noreturn);
        state.ctx.base_line = saved_base_line;

        return;
    }

    // Skip if called is null (shouldn't happen anymore, but keep for safety)
    if (@TypeOf(called) == @TypeOf(null)) return tag.splatForgetValues(state.refinements);

    const function: *const anyopaque = if (@typeInfo(@TypeOf(called)) == .@"fn") &called else called;
    if (recursesTooDeep(state.ctx, function)) {
        // Like a function that exits: only paths that end the recursion earlier go on
        state.results[index].refinement = try state.refinements.appendEntity(.noreturn);
        return;
    }
    try startCall(state.ctx, function);

    // Direct call to known function
    // Save caller's base_line - callee will set its own
    const saved_base_line = state.ctx.base_line;
    // Call function with ctx, refinements, return_slot, and args slice
    // FnInterpreter uses *anyopaque for Context and Refinements to break import cycles
    const return_gid = try called(@ptrCast(state.ctx), @ptrCast(state.refinements), return_slot, arg_gids);
    // Restore caller's base_line
    state.ctx.base_line = saved_base_line;
    // Dispatch to analyses for post-call processing (e.g., clear "returned" flags)
    tag.splatCallReturn(state.refinements, return_gid);
    // Update result with actual returned GID (may differ from return_slot)
    state.results[index].refinement = return_gid;
    endCall(state, index, fqn);
}

/// How many levels of a recursion are followed if nothing is known about when it ends
const max_blind_levels = 3;
/// How many calls a recursion can make if something is known at each level, but other branches could go either
/// way. What is known can be about something else, and a function can call itself more than once. After that, it
/// is followed as far as if nothing was known.
const max_recursive_calls = 200;

fn startCall(ctx: *Context, function: *const anyopaque) !void {
    for (ctx.active_calls.items) |*active| {
        if (active.function != function) continue;
        active.recursive_calls += 1;
        break; // the outermost one
    }
    try ctx.active_calls.append(ctx.allocator, .{
        .function = function,
        .known_branches = ctx.known_branches,
        .unknown_branches = ctx.unknown_branches,
    });
}

/// Whether another call of a function that is running already isn't followed. Both branches of a condition run
/// unless it is known, so a recursion only ends where CLR knows something, e.g. that a list has no next node.
fn recursesTooDeep(ctx: *Context, function: *const anyopaque) bool {
    var known = ctx.known_branches;
    var unknown = ctx.unknown_branches;
    var blind: usize = 0; // innermost levels at which nothing was known
    var only_blind = true;
    var open: usize = 0; // levels with a branch that could go either way
    var outermost: usize = undefined; // set if there is a level
    var i = ctx.active_calls.items.len;
    while (i > 0) {
        i -= 1;
        const active = ctx.active_calls.items[i];
        if (active.function != function) continue;
        if (active.known_branches != known) only_blind = false;
        if (only_blind) blind += 1;
        if (active.unknown_branches != unknown) open += 1;
        known = active.known_branches;
        unknown = active.unknown_branches;
        outermost = i;
    }
    if (blind < max_blind_levels) {
        if (open < max_blind_levels) return false;
        if (ctx.active_calls.items[outermost].recursive_calls < max_recursive_calls) return false;
    }
    ctx.cut_recursion = @min(outermost, ctx.cut_recursion orelse outermost); // none was cut before
    return true;
}

/// Called when a call ended. If a recursion in it was cut, and no path returned, then the code after the call is
/// skipped, which would otherwise go unnoticed.
fn endCall(state: State, index: usize, fqn: []const u8) void {
    const ctx = state.ctx;
    const ended = ctx.active_calls.items.len;
    _ = ctx.active_calls.pop().?;
    const outermost = ctx.cut_recursion orelse return; // the usual case
    if (outermost < ended - 1) return; // the recursion goes on
    ctx.cut_recursion = null;
    if (!neverReturned(state, index)) return;
    // Like when errors are printed, there is nothing to do if it fails
    ctx.writer.print("WARNING: no end found for the recursion of {s}, so the code after this call isn't checked:\n", .{fqn}) catch {};
    ctx.writer.print("  {s}:{d}\n", .{ ctx.meta.file, ctx.meta.line }) catch {};
}

fn rewriteMemAsBytesResult(state: State, index: usize, args: []const tag.Src) !void {
    if (args.len < 1) return;

    const src_ptr_gid: Gid = switch (args[0]) {
        .inst => |inst| state.results[inst].refinement orelse return,
        .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return,
        .fnptr => return,
    };

    const src_ptr_ref = state.refinements.at(src_ptr_gid);
    if (src_ptr_ref.* != .pointer) return;

    const result_gid = state.results[index].refinement orelse return;
    const old_result = state.refinements.at(result_gid).*;
    const old_analyte = if (old_result == .pointer) old_result.pointer.analyte else Analyte{};

    state.refinements.at(result_gid).* = .{ .pointer = .{
        .analyte = old_analyte,
        .info = .{
            .to = src_ptr_ref.pointer.info.to,
            .raw_bytes = .readonly,
        },
    } };
}

/// Dispatch call info to all analysis modules' runtime filters.
/// Each analysis module implements a `call` function that receives FQN at runtime
/// and returns true if it intercepts (handles) the call.
/// Returns true if ANY module intercepts (returns true).
pub fn splatCall(
    state: State,
    index: usize,
    return_type: tag.Type,
    args: []const tag.Src,
    fqn: []const u8,
) !bool {
    var intercepted = false;
    inline for (Analyte.analyses, 0..) |Analysis, i| {
        if (@hasDecl(Analysis, "call")) {
            const should = if (state.restrict) |restricted| @intFromEnum(restricted) == i else true;
            if (should) {
                if (try Analysis.call(state, index, return_type, args, fqn)) {
                    intercepted = true;
                }
            }
        }
    }
    return intercepted;
}

/// Store a function pointer constant with its specific function as a choice.
/// This creates an fnptr refinement with the given function in its choices array.
/// Called when storing a function pointer constant like `fp = &some_func`.
pub fn storeFnptr(state: State, index: usize, ptr: tag.Src, func: tag.FnInterpreter) !void {
    // Get pointer GID following the same pattern as Store.apply
    const ptr_gid: ?Gid = switch (ptr) {
        .inst => |p| state.results[p].refinement,
        .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
        .fnptr => null,
    };

    const effective_ptr_gid = ptr_gid orelse {
        // Fallback: just mark as void and return
        state.results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });
        return;
    };

    const ptr_ref = state.refinements.at(effective_ptr_gid);
    if (ptr_ref.* != .pointer) {
        state.results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });
        return;
    }

    // The pointer should point to an fnptr
    const pointee_gid = ptr_ref.pointer.info.to;
    const pointee_ref = state.refinements.at(pointee_gid);

    // Verify it's an fnptr and set choices to include this function
    if (pointee_ref.* == .fnptr) {
        // Create new choices array with this function
        const allocator = state.refinements.list.allocator;
        const new_choices = try allocator.alloc(core.FnInterpreter, 1);
        new_choices[0] = func;

        // Free old choices if allocated
        if (pointee_ref.fnptr.choices.len > 0) {
            allocator.free(pointee_ref.fnptr.choices);
        }
        pointee_ref.fnptr.choices = new_choices;
    }

    // Mark as defined via analysis dispatch - use store tag
    const store_payload = tag.Store{ .ptr = ptr, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .fnptr = .{} } } } };
    try tag.splat(.store, state, index, store_payload);

    // The store instruction itself gets void refinement
    state.results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });
}

/// Execute both branches of a conditional, then merge results.
/// Both branches are executed to get conservative analysis results.
pub fn cond_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
) !void {
    _ = try runCondBr(state, index, true_fn, false_fn, null, false, null);
}

/// How a path ended at a null check.
pub const PathEnd = enum {
    /// It returned, exited the program, or left a loop or its current run
    left,
    /// It goes on at the end of a block around the check
    jumped,
};

/// How a branch can end, as far as the code tells.
pub const BranchEnd = enum {
    /// It goes on after the branches, or jumps to the end of a block around them
    goes_on,
    /// The same, unless it returns first, or a function that it calls doesn't return
    may_end,
    /// It never goes on
    ends,
};

/// A `cond_br` with a branch that may end. If every branch that can end did, the result says whether
/// others go on, and the caller has to skip the code that isn't reached. Null if there is nothing to skip.
pub fn ending_cond_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
    comptime ends: [2]BranchEnd,
) !?PathEnd {
    const end = try runCondBr(state, index, true_fn, false_fn, null, false, &ends);
    if (end != null) markPathEnd(state, index);
    return end;
}

/// Like `null_check_br`, if a branch may end. The path only ends if the branch with the value did, or
/// can't run. `.left` says that the other one ended too.
pub fn ending_null_check_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
    comptime ends: [2]BranchEnd,
) !?PathEnd {
    const end = try runCondBr(state, index, true_fn, false_fn, null, true, &ends);
    if (end != null) markPathEnd(state, index);
    return end;
}

/// How often a loop can run with known values. Then they are forgotten, so that it converges.
const max_known_runs = 8;

/// The value of a boolean, if it is known. Codegen only asks if it can be.
pub fn known_condition(state: State, condition: usize) ?bool {
    return (known_value(state, condition) orelse return null) != 0; // both branches can run
}

fn known_value(state: State, inst: usize) ?i64 {
    return tag.splatKnownValue(state.refinements, state.results[inst].refinement.?);
}

/// The case that a switch takes, if its operand is known. Each case has ranges of integers, including
/// their ends. The last case is for all other values if it has none.
pub fn known_case(state: State, operand: usize, cases: []const []const [2]i64) ?usize {
    const value = known_value(state, operand) orelse return null; // every case can run
    for (cases, 0..) |ranges, i| {
        for (ranges) |range| if (value >= range[0] and value <= range[1]) return i;
    }
    if (cases[cases.len - 1].len > 0) return null; // the compiler left out what it takes for impossible
    return cases.len - 1;
}

/// A `cond_br` whose condition is known. The caller has to skip the code that only the other branch reaches.
pub fn known_cond_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
    condition: bool,
    comptime ends: [2]BranchEnd,
) !PathEnd {
    state.ctx.known_branches += 1;
    const end = (try runCondBr(state, index, true_fn, false_fn, condition, false, &ends)).?;
    if (end == .left) markPathEnd(state, index);
    return end;
}

/// Like `known_cond_br`, for a switch.
pub fn known_switch_br(
    state: State,
    comptime index: usize,
    comptime case_fns: anytype,
    case: usize,
    comptime ends: [case_fns.len]BranchEnd,
) !PathEnd {
    state.ctx.known_branches += 1;
    const end = (try runSwitchBr(state, index, case_fns, &ends, case)).?;
    if (end == .left) markPathEnd(state, index);
    return end;
}

/// For localsAreStale. A check always has a condition otherwise.
fn markPathEnd(state: State, index: usize) void {
    state.results[index].inst_tag = .{ .cond_br = .{ .branch = false, .condition_idx = null } };
}

/// How the path ended if every branch that can end did. Whether a branch has a `.noreturn` result
/// doesn't tell: another path in it can go on.
fn endOfBranches(ends: []const BranchEnd, branches: []const State) ?PathEnd {
    var end: PathEnd = .left;
    for (ends, branches) |branch_end, branch| switch (branch_end) {
        .goes_on => end = .jumped,
        .may_end => if (!branch.branch_returns.?.*) return null,
        .ends => {},
    };
    return end;
}

/// How the path ended if only this branch runs. If it can end but didn't, it went on.
fn endOfKnownBranch(end: BranchEnd, branch: State) PathEnd {
    return endOfBranches(&.{end}, &.{branch}) orelse .jumped;
}

/// A `cond_br` that checks for null or an error, where the branch without a value goes elsewhere, e.g.
/// `orelse return` or `catch break`, or exits the program. If it is known that there is no value, the branch that needs
/// the value isn't run, and the caller has to skip the code that only this branch reaches. Null if
/// there is nothing to skip.
pub fn null_check_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
) !?PathEnd {
    const end = try runCondBr(state, index, true_fn, false_fn, null, true, null);
    if (end != null) markPathEnd(state, index);
    return end;
}

/// What a function hands to its caller at its end: the return slot, or `.noreturn` if no path returned.
/// The slot itself stays as it is, because the targets of a function pointer share one.
pub fn returnedGid(state: State) !Gid {
    // Every return that is reached is recorded, also a final one
    if (state.early_returns.?.items.len > 0) return state.return_gid;
    return state.refinements.appendEntity(.noreturn);
}

/// Whether the function called by an instruction didn't return, e.g. because it exits the program. The
/// caller then has to skip the code that only this path reaches.
pub fn neverReturned(state: State, index: usize) bool {
    return state.refinements.at(state.results[index].refinement.?).* == .noreturn;
}

/// Like `neverReturned`, for a call that another path passes by. A `.noreturn` result would say that the
/// whole branch doesn't go on, so it is removed.
pub fn skipsUnreturned(state: State, index: usize) bool {
    if (!neverReturned(state, index)) return false;
    state.results[index].refinement = null;
    return true;
}

/// End a branch or a loop body early, because `null_check_br` or a call ended the path.
pub fn endPath(state: State, end: PathEnd) void {
    // Like after `br`, a jump out of the branch still takes part in the merge
    if (end == .left) state.branch_returns.?.* = true;
}

/// Start a block that a jump can leave before its end, e.g. with `break :blk` or `continue`. The code that the
/// jump skips only runs on the other paths, so every path keeps its own state until `close_block`.
pub fn open_block(state: State, block: usize) !void {
    const allocator = state.ctx.allocator;
    const refinements = try allocator.create(Refinements);
    refinements.* = try state.refinements.clone(allocator);
    try state.ctx.block_stack.append(allocator, .{
        .block = block,
        .results = try allocator.dupe(Inst, state.results),
        .refinements = refinements,
    });
}

/// Keep the state of a path that jumps to the end of an open block. Does nothing for other blocks.
pub fn collectJump(state: State, block: usize) !void {
    const ctx = state.ctx;
    const frame = for (ctx.block_stack.items) |*frame| {
        if (frame.block == block) break frame;
    } else return; // nothing is skipped, or the block belongs to a loop
    const refinements = try ctx.allocator.create(Refinements);
    refinements.* = try state.refinements.clone(ctx.allocator);
    try frame.ends.append(ctx.allocator, .{ .results = try ctx.allocator.dupe(Inst, state.results), .refinements = refinements });
    if (frame.meta == null) frame.meta = ctx.meta;
    // The branch doesn't go on after the ones around it
    if (state.branch_returns) |returns| returns.* = true;
}

/// Merge the paths that reached the end of the block. False if none did, so the code after it isn't reached.
pub fn close_block(state: State, block: usize) !bool {
    const ctx = state.ctx;
    var frame = ctx.block_stack.pop().?;
    defer frame.deinit(ctx.allocator);
    std.debug.assert(frame.block == block); // blocks are nested
    if (frame.ends.items.len == 0) return false;

    // The paths are changes to the state before the block, so go back to it
    @memcpy(state.results, frame.results);
    state.refinements.deinit();
    state.refinements.* = frame.refinements.?.*;
    ctx.allocator.destroy(frame.refinements.?);
    frame.refinements = null;
    if (state.branch_returns) |returns| returns.* = false;

    var states: std.ArrayListUnmanaged(State) = .empty;
    defer states.deinit(ctx.allocator);
    // Messages name the first path, so begin with the one that ran the whole block
    var i = frame.ends.items.len;
    while (i > 0) {
        i -= 1;
        try states.append(ctx.allocator, .{
            .ctx = ctx,
            .results = frame.ends.items[i].results,
            .refinements = frame.ends.items[i].refinements,
            .return_gid = state.return_gid,
        });
    }
    const meta = ctx.meta;
    defer ctx.meta = meta;
    ctx.meta = frame.meta.?; // set with the first end
    try tag.splatMerge(.cond_br, state.results, ctx, state.refinements, states.items, null, @intCast(state.refinements.list.items.len), state.copied_gids);
    return true;
}

/// The check for another run in a `slice_loop`.
pub fn slice_cond_br(
    state: State,
    comptime index: usize,
    comptime loop_index: usize,
    comptime block_index: usize,
    comptime slice: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
) !void {
    if (state.refinements.isCounted(loop_index)) {
        return counted_cond_br(state, index, loop_index, block_index, runsOver(state, slice).?, true_fn, false_fn);
    }
    const Run = struct {
        /// All elements share a state, but every run uses another one
        fn start(run_state: State) anyerror!void {
            const frames = run_state.ctx.loop_stack.items;
            var i = frames.len;
            const before = while (i > 0) {
                i -= 1;
                if (frames[i].block_idx == loop_index - 1) break frames[i].pre_loop_refinements.?; // runLoop sets both
            } else unreachable; // this is a condition of the loop
            try tag.splatNextElement(before, run_state.refinements, run_state.results[slice].refinement.?);
            return true_fn(run_state);
        }
    };
    return counted_cond_br(state, index, loop_index, block_index, 0, Run.start, false_fn); // the runs aren't used
}

/// The `cond_br` that decides whether a counted loop does another run. Unlike for other conditions,
/// it is known which branch runs.
pub fn counted_cond_br(
    state: State,
    comptime index: usize,
    comptime loop_index: usize,
    comptime block_index: usize,
    runs: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
) !void {
    if (!state.refinements.isCounted(loop_index)) {
        try open_block(state, block_index);
        try cond_br(state, index, true_fn, false_fn);
        if (!try close_block(state, block_index)) endPath(state, .left);
        return;
    }
    const run = state.refinements.currentRun(loop_index);
    if (run != Refinements.rest_run and run >= runs) {
        _ = try runCondBr(state, index, true_fn, false_fn, false, false, null);
        return;
    }

    // Several paths can end the run, e.g. with `continue`. Each skips what follows it, so their
    // states are collected and merged here, like those of the paths that leave a loop.
    const ctx = state.ctx;
    const base_len: Gid = @intCast(state.refinements.list.items.len);
    try ctx.loop_stack.append(ctx.allocator, .{
        .block_idx = block_index,
        .br_states = .empty,
        .deferred_region_gids = .empty,
        .pre_loop_refinements = null, // nothing looks at it
    });
    _ = try runCondBr(state, index, true_fn, false_fn, true, false, null);
    var frame = ctx.loop_stack.pop().?;
    defer frame.deinit(ctx.allocator);

    const ends = frame.br_states.get(block_index) orelse {
        // Every path leaves the loop
        state.branch_returns.?.* = true;
        return;
    };
    var states: std.ArrayListUnmanaged(State) = .empty;
    defer states.deinit(ctx.allocator);
    for (ends.items) |end| try states.append(ctx.allocator, .{
        .ctx = ctx,
        .results = end.results,
        .refinements = end.refinements,
        .return_gid = state.return_gid,
    });
    try tag.splatMerge(.loop, state.results, ctx, state.refinements, states.items, null, base_len, state.copied_gids);
}

/// `condition` is null unless only one of the branches runs. With `can_end`, a path that needs the
/// value of a known null or error ends, and the result says how. The same goes for `ends` if the
/// branches end themselves. Otherwise the result is null.
fn runCondBr(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
    condition: ?bool,
    can_end: bool,
    ends: ?*const [2]BranchEnd,
) !?PathEnd {
    const ctx = state.ctx;
    const results = state.results;
    const return_gid = state.return_gid;

    // Clone results and refinements for each branch
    const true_results = try clone_results_list(results, ctx.allocator);
    defer clear_results_list(true_results, ctx.allocator);
    var true_refinements = try state.refinements.clone(ctx.allocator);
    defer true_refinements.deinit();

    const false_results = try clone_results_list(results, ctx.allocator);
    defer clear_results_list(false_results, ctx.allocator);
    var false_refinements = try state.refinements.clone(ctx.allocator);
    defer false_refinements.deinit();

    // Create GID tracking lists for each branch
    var true_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer true_created.deinit(ctx.allocator);
    var true_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer true_modified.deinit(ctx.allocator);

    var false_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer false_created.deinit(ctx.allocator);
    var false_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer false_modified.deinit(ctx.allocator);

    // Track if each branch returns (for merge exclusion)
    var true_returns: bool = false;
    var false_returns: bool = false;

    // Create branch-local early_returns lists (will be propagated to parent)
    var true_early_returns: std.ArrayListUnmanaged(State) = .empty;
    var false_early_returns: std.ArrayListUnmanaged(State) = .empty;

    // Build state for each branch - same ctx, cloned refinements
    // Propagate dispatch_target, copied_gids, and base_gid so switch_dispatch works inside cond_br
    const true_state = State{
        .ctx = ctx,
        .results = true_results,
        .refinements = &true_refinements,
        .return_gid = return_gid,
        .base_gid = state.base_gid,
        .created_gids = &true_created,
        .modified_gids = &true_modified,
        .branch_returns = &true_returns,
        .early_returns = &true_early_returns,
        .dispatch_target = state.dispatch_target,
        .copied_gids = state.copied_gids,
        .restrict = state.restrict,
    };
    const false_state = State{
        .ctx = ctx,
        .results = false_results,
        .refinements = &false_refinements,
        .return_gid = return_gid,
        .base_gid = state.base_gid,
        .created_gids = &false_created,
        .modified_gids = &false_modified,
        .branch_returns = &false_returns,
        .early_returns = &false_early_returns,
        .dispatch_target = state.dispatch_target,
        .copied_gids = state.copied_gids,
        .restrict = state.restrict,
    };

    // Save ctx.meta before branches execute (they modify it via dbg_stmt)
    // The merge should use the meta at the cond_br, not inside a branch
    const saved_meta = ctx.meta;
    const saved_trace = ctx.captureTrace();

    // Execute both branches (they modify their cloned state)
    var true_ran = true;
    var false_ran = true;
    if (condition) |is_true| {
        ctx.branch_is_chosen = true;
        if (is_true) try true_fn(true_state) else try false_fn(false_state);
        // Leave the other branch out of the merge
        if (is_true) false_returns = true else true_returns = true;
    } else {
        true_ran = try runBranch(true_fn, true_state);
        false_ran = try runBranch(false_fn, false_state);
    }
    var path_end: ?PathEnd = null;
    if (condition) |is_true| {
        // Counted loops skip nothing
        if (ends) |branch_ends| path_end = endOfKnownBranch(branch_ends[if (is_true) 0 else 1], if (is_true) true_state else false_state);
    } else if (!true_ran or !false_ran) {
        ctx.restoreExecutionPoint(saved_meta, saved_trace);
        if (!true_ran) path_end = try skipBranch(state, true_fn, true_state, false_state, can_end);
        if (!false_ran) path_end = try skipBranch(state, false_fn, false_state, true_state, can_end);
    } else if (ends) |branch_ends| {
        path_end = endOfBranches(branch_ends, &.{ true_state, false_state });
        if (can_end and path_end == .jumped) {
            // The code after a null check is skipped for the branch with the value
            const with_value: usize = if (needsValue(state, true_results[0].inst_tag.?.cond_br)) 0 else 1;
            if (branch_ends[with_value] == .goes_on) path_end = null;
        }
    }

    // Restore ctx.meta for the merge - errors should point to the cond_br location
    ctx.restoreExecutionPoint(saved_meta, saved_trace);

    // Record base_len BEFORE creating void - branches may have created entities at same indices
    const branch_base_len: Gid = @intCast(state.refinements.list.items.len);

    // Mark the block instruction as void
    results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });

    // Merge: walk results and call analysis merge for each slot that has refinements
    // Pass null for merge_base_gid - regular branch merges should merge all entities
    // Pass branch_base_len so splatMerge knows which entities existed before branches
    // Pass state.copied_gids to track copyTo destinations across nested merges
    const branches = [_]State{ true_state, false_state };
    try tag.splatMerge(.cond_br, results, ctx, state.refinements, &branches, null, branch_base_len, state.copied_gids);

    // Propagate early_returns to parent if tracking (ownership transfer)
    if (state.early_returns) |parent_early| {
        try addEarlyReturns(parent_early, ctx.allocator, true_early_returns.items, branch_base_len);
        try addEarlyReturns(parent_early, ctx.allocator, false_early_returns.items, branch_base_len);
    } else {
        // No parent tracking - free the Refinements
        for (true_early_returns.items) |s| {
            s.refinements.deinit();
            ctx.allocator.destroy(s.refinements);
        }
        for (false_early_returns.items) |s| {
            s.refinements.deinit();
            ctx.allocator.destroy(s.refinements);
        }
    }
    // Free the branch ArrayLists (the States are either transferred or freed above)
    true_early_returns.deinit(ctx.allocator);
    false_early_returns.deinit(ctx.allocator);

    // Propagate created/modified GIDs to parent's lists if tracking
    if (state.created_gids) |parent_created| {
        try parent_created.appendSlice(ctx.allocator, true_created.items);
        try parent_created.appendSlice(ctx.allocator, false_created.items);
    }
    if (state.modified_gids) |parent_modified| {
        try parent_modified.appendSlice(ctx.allocator, true_modified.items);
        try parent_modified.appendSlice(ctx.allocator, false_modified.items);
    }
    return path_end;
}

/// Run a branch function. False if the branch can't run, e.g. because it needs the value of an
/// optional that is known to be null. Branch functions apply `.cond_br` first, so nothing else ran.
fn runBranch(comptime branch_fn: fn (State) anyerror!void, branch: State) !bool {
    branch_fn(branch) catch |err| switch (err) {
        error.BranchCannotRun => return false,
        else => return err,
    };
    return true;
}

/// Exclude a branch that can't run from the merge.
///
/// If the other branch doesn't continue either, e.g. `orelse return` or `orelse continue`, the code
/// after the branches never runs. It is still analyzed, and may use what this branch produces. The analyses then either
/// report the problem or change `branch` so that it can run. With `can_end`, the caller skips that
/// code instead, if the branch needs the value of a known null or error.
fn skipBranch(state: State, comptime branch_fn: fn (State) anyerror!void, branch: State, other: State, can_end: bool) !?PathEnd {
    const params = branch.results[0].inst_tag.?.cond_br; // the first thing a branch function applies
    const other_fails = !other.branch_returns.?.* and endsInUnreachable(other.results);
    if (can_end and !other_fails and needsValue(state, params) and !continuesAsIfChecked(state, params, other)) {
        branch.branch_returns.?.* = true;
        return if (other.branch_returns.?.* or endsInCall(other.results)) .left else .jumped;
    }
    const block_idx = enclosingBlock(state.results, params.condition_idx.?);
    const goes_on = if (isWhileBody(state, block_idx))
        // The skipped branch is the body, or the exit and then the body has to go on
        params.branch or !other.branch_returns.?.* or continuesAfter(state, other, state.ctx.loop_stack.getLast().block_idx)
    else
        continuesAfter(state, other, block_idx);
    if (!other_fails and goes_on) {
        branch.branch_returns.?.* = true;
        return null;
    }

    // Start over from the state before the branch
    @memcpy(branch.results, state.results);
    const restarted = try state.refinements.clone(state.ctx.allocator);
    branch.refinements.deinit();
    branch.refinements.* = restarted;
    try tag.splatBranchCannotRun(branch, params, other_fails);
    try branch_fn(branch);
    return null;
}

/// Whether a branch of a check for null or an error is the one for a value.
fn needsValue(state: State, params: tag.CondBr) bool {
    const true_has_value = switch (state.results[params.condition_idx.?].inst_tag.?) {
        .is_non_null, .is_non_err => true,
        .is_null => false,
        else => |t| std.debug.panic("null_check_br: condition is {s}, not a check for null or an error", .{@tagName(t)}),
    };
    return params.branch == true_has_value;
}

/// If the branch for null returns an error, ending the path can leave a function that always fails.
/// `try` can't end a path, so it would report that. The code after the check is still analyzed then,
/// unless a known null doesn't even have a stand-in for the value.
fn continuesAsIfChecked(state: State, params: tag.CondBr, other: State) bool {
    const src = switch (state.results[params.condition_idx.?].inst_tag.?) {
        .is_non_null => |t| t.src,
        .is_null => |t| t.src,
        else => return false, // the error is already known
    };
    const returns_error = for (other.early_returns.?.items) |early_return| {
        if (tag.returnsError(early_return)) break true;
    } else false;
    if (!returns_error) return false;
    // Only optionals that are tracked for an instruction can be known to be null
    const refinements = state.refinements;
    const payload = refinements.at(refinements.at(state.results[src.inst].refinement.?).optional.to);
    return switch (payload.*) {
        .pointer => |p| switch (refinements.at(p.info.to).*) {
            .recursive => false,
            .@"struct", .@"union" => !tag.splatTargetAbsent(refinements, p.info.to),
            else => true,
        },
        .pointer_union, .recursive, .unimplemented => false,
        else => true,
    };
}

/// Whether a path reached `unreachable` or a panic.
fn endsInUnreachable(results: []const Inst) bool {
    const unreach = findUnreach(results) orelse return false;
    return !followsCall(results, unreach);
}

/// Whether a path ended in a call that doesn't return, e.g. std.process.exit. That is also followed by
/// `.unreach`, but isn't an error.
fn endsInCall(results: []const Inst) bool {
    const unreach = findUnreach(results) orelse return false;
    return followsCall(results, unreach);
}

fn findUnreach(results: []const Inst) ?usize {
    for (results, 0..) |inst, i| {
        const inst_tag = inst.inst_tag orelse continue; // a call, or not reached
        if (inst_tag == .unreach) return i;
    }
    return null;
}

fn followsCall(results: []const Inst, unreach: usize) bool {
    const previous = results[unreach - 1]; // .cond_br is at index 0
    return previous.refinement != null and (previous.inst_tag == null or previous.inst_tag.? == .noop);
}

/// The last block that started before the condition of a branch. That is the block around the branches,
/// unless the condition contains blocks itself. Then no branch breaks from it.
fn enclosingBlock(results: []const Inst, condition_idx: usize) ?usize {
    var i = condition_idx;
    while (i > 0) {
        i -= 1;
        const inst_tag = results[i].inst_tag orelse continue; // a call, or not reached
        if (inst_tag == .block) return i;
    }
    return null;
}

/// Whether `branch` continues with the code after the block around it, with the block's value.
/// False if only branches inside of it do.
fn continuesAfter(state: State, branch: State, block_idx: ?usize) bool {
    const block = block_idx orelse return false; // not in a block
    for (state.results, branch.results) |before, after| {
        const inst_tag = after.inst_tag orelse continue; // a call, or not reached
        if (inst_tag != .br or inst_tag.br.block != block) continue;
        const ran_before = before.inst_tag != null and before.inst_tag.? == .br;
        if (!ran_before) return true;
    }
    return false;
}

/// Whether a block is the whole body of a `while` that checks an optional. Then only the `repeat`
/// follows the branches, so nothing uses what a skipped body would produce.
/// The loop's exit block, the loop and its body block have consecutive indices.
fn isWhileBody(state: State, block_idx: ?usize) bool {
    const frames = state.ctx.loop_stack.items;
    if (frames.len == 0) return false; // not in a loop
    // A counted loop also has a frame for the block of the current run
    const counted = state.refinements.counted_runs.getLastOrNull();
    if (frames.len > 1 and counted != null and counted.?.loop == frames[frames.len - 2].block_idx + 1) return false;
    return block_idx != null and block_idx.? == frames[frames.len - 1].block_idx + 2;
}

/// Parameters for remap_br - passed from codegen to set up both branches
pub const RemapBrParams = struct {
    /// Source slice being remapped
    old_slice: tag.Src,
    /// Return type for creating result refinement
    return_type: tag.Type,
    /// Instruction index of the original remap call (for result placement)
    call_idx: usize,
};

/// Execute a remap branch - fused call(remap) + is_non_null + cond_br.
/// Sets up result slots for both branches with proper memory_safety semantics,
/// then executes them. Unlike cond_br, this handles remap-specific setup:
/// - Success branch: old slice freed, new slice allocated, optional non-null
/// - Failure branch: old slice valid, optional null
pub fn remap_br(
    state: State,
    comptime index: usize,
    comptime true_fn: fn (State) anyerror!void,
    comptime false_fn: fn (State) anyerror!void,
    params: RemapBrParams,
) !void {
    const ctx = state.ctx;
    const results = state.results;
    const return_gid = state.return_gid;

    // Resolve old_slice GID from parent state BEFORE cloning
    const old_slice_gid: Gid = switch (params.old_slice) {
        .inst => |inst| results[inst].refinement.?,
        .interned => |interned| state.refinements.getGlobal(interned.ip_idx).?,
        .fnptr => @panic("remap_br: old_slice cannot be fnptr"),
    };

    results[params.call_idx].is_remap_result = true;

    // Clone results and refinements for each branch
    const true_results = try clone_results_list(results, ctx.allocator);
    defer clear_results_list(true_results, ctx.allocator);
    var true_refinements = try state.refinements.clone(ctx.allocator);
    defer true_refinements.deinit();

    const false_results = try clone_results_list(results, ctx.allocator);
    defer clear_results_list(false_results, ctx.allocator);
    var false_refinements = try state.refinements.clone(ctx.allocator);
    defer false_refinements.deinit();

    // === SUCCESS BRANCH SETUP ===
    // Create result: optional with FRESH payload structure (not copied from old_slice).
    // This is critical: remap returns a NEW slice pointing to new memory.
    const success_result_gid: Gid = blk: {
        const return_ref = try tag.typeToRefinement(params.return_type, &true_refinements);
        const gid = try true_refinements.appendEntity(return_ref);
        true_results[params.call_idx].refinement = gid;
        // Initialize structural state (undefined_safety, etc.) but NOT memory_safety
        tag.splatInit(&true_refinements, gid, ctx, .runtime);
        break :blk gid;
    };

    // === FAILURE BRANCH SETUP ===
    // Create result: null optional (fresh from type)
    const failure_result_gid: Gid = blk: {
        const return_ref = try tag.typeToRefinement(params.return_type, &false_refinements);
        const gid = try false_refinements.appendEntity(return_ref);
        false_results[params.call_idx].refinement = gid;
        // Initialize structural state
        tag.splatInit(&false_refinements, gid, ctx, .runtime);
        break :blk gid;
    };

    // Set up memory_safety and null_safety for each branch via analysis dispatch
    tag.splatRemapSetup(&true_refinements, ctx, true, old_slice_gid, success_result_gid);
    tag.splatRemapSetup(&false_refinements, ctx, false, old_slice_gid, failure_result_gid);

    // Create GID tracking lists for each branch
    var true_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer true_created.deinit(ctx.allocator);
    var true_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer true_modified.deinit(ctx.allocator);

    var false_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer false_created.deinit(ctx.allocator);
    var false_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
    defer false_modified.deinit(ctx.allocator);

    // Track if each branch returns
    var true_returns: bool = false;
    var false_returns: bool = false;

    // Create branch-local early_returns lists
    var true_early_returns: std.ArrayListUnmanaged(State) = .empty;
    var false_early_returns: std.ArrayListUnmanaged(State) = .empty;

    // Build state for each branch
    const true_state = State{
        .ctx = ctx,
        .results = true_results,
        .refinements = &true_refinements,
        .return_gid = return_gid,
        .base_gid = state.base_gid,
        .created_gids = &true_created,
        .modified_gids = &true_modified,
        .branch_returns = &true_returns,
        .early_returns = &true_early_returns,
        .dispatch_target = state.dispatch_target,
        .copied_gids = state.copied_gids,
    };
    const false_state = State{
        .ctx = ctx,
        .results = false_results,
        .refinements = &false_refinements,
        .return_gid = return_gid,
        .base_gid = state.base_gid,
        .created_gids = &false_created,
        .modified_gids = &false_modified,
        .branch_returns = &false_returns,
        .early_returns = &false_early_returns,
        .dispatch_target = state.dispatch_target,
        .copied_gids = state.copied_gids,
    };

    // Save ctx.meta before branches execute
    const saved_meta = ctx.meta;
    const saved_trace = ctx.captureTrace();

    // Execute both branches (no RemapBranch tag injection - setup is already done)
    try true_fn(true_state);
    try false_fn(false_state);

    // Restore ctx.meta for the merge
    ctx.restoreExecutionPoint(saved_meta, saved_trace);

    // Create parent refinement for call_idx so merge has a target to merge into
    {
        const return_ref = try tag.typeToRefinement(params.return_type, state.refinements);
        const parent_result_gid = try state.refinements.appendEntity(return_ref);
        results[params.call_idx].refinement = parent_result_gid;
        tag.splatInit(state.refinements, parent_result_gid, ctx, .runtime);
    }

    // Record base_len BEFORE creating void
    const branch_base_len: Gid = @intCast(state.refinements.list.items.len);

    // Mark the remap_br instruction as void
    results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });

    // Merge branches (use cond_br merge - it's just a regular branch merge now)
    const branches = [_]State{ true_state, false_state };
    try tag.splatMerge(.cond_br, results, ctx, state.refinements, &branches, null, branch_base_len, state.copied_gids);

    // Propagate early_returns to parent if tracking
    if (state.early_returns) |parent_early| {
        try addEarlyReturns(parent_early, ctx.allocator, true_early_returns.items, branch_base_len);
        try addEarlyReturns(parent_early, ctx.allocator, false_early_returns.items, branch_base_len);
    } else {
        for (true_early_returns.items) |s| {
            s.refinements.deinit();
            ctx.allocator.destroy(s.refinements);
        }
        for (false_early_returns.items) |s| {
            s.refinements.deinit();
            ctx.allocator.destroy(s.refinements);
        }
    }
    true_early_returns.deinit(ctx.allocator);
    false_early_returns.deinit(ctx.allocator);

    // Propagate created/modified GIDs to parent's lists if tracking
    if (state.created_gids) |parent_created| {
        try parent_created.appendSlice(ctx.allocator, true_created.items);
        try parent_created.appendSlice(ctx.allocator, false_created.items);
    }
    if (state.modified_gids) |parent_modified| {
        try parent_modified.appendSlice(ctx.allocator, true_modified.items);
        try parent_modified.appendSlice(ctx.allocator, false_modified.items);
    }
}

/// Handle switch statement with N case branches plus optional else.
/// All branches are executed to get conservative analysis results.
/// Uses comptime tuple of function pointers for the case functions.
pub fn switch_br(
    state: State,
    comptime index: usize,
    comptime case_fns: anytype,
) !void {
    _ = try runSwitchBr(state, index, case_fns, null, null);
}

/// Like `ending_cond_br`, for a switch.
pub fn ending_switch_br(
    state: State,
    comptime index: usize,
    comptime case_fns: anytype,
    comptime ends: [case_fns.len]BranchEnd,
) !?PathEnd {
    const end = try runSwitchBr(state, index, case_fns, &ends, null);
    if (end != null) markPathEnd(state, index);
    return end;
}

/// The result is null without `ends`. With it, the caller ends the path. Only the known case runs, which
/// needs `ends`.
fn runSwitchBr(
    state: State,
    comptime index: usize,
    comptime case_fns: anytype,
    ends: ?[]const BranchEnd,
    known_case_index: ?usize,
) !?PathEnd {
    // Large switch statements (e.g., byte-based tokenizers) need higher branch limit
    @setEvalBranchQuota(100000);

    const ctx = state.ctx;
    const results = state.results;
    const return_gid = state.return_gid;

    const num_cases = case_fns.len;

    // Create arrays for each branch's cloned state
    var branch_results: [num_cases][]Inst = undefined;
    var branch_refinements: [num_cases]Refinements = undefined;
    var branch_created: [num_cases]std.ArrayListUnmanaged(Refinements.Gid) = undefined;
    var branch_modified: [num_cases]std.ArrayListUnmanaged(Refinements.Gid) = undefined;
    var branch_returns: [num_cases]bool = @splat(false);
    var branch_early_returns: [num_cases]std.ArrayListUnmanaged(State) = undefined;

    // Clone state for each branch - same ctx, cloned refinements
    inline for (0..num_cases) |i| {
        branch_results[i] = try clone_results_list(results, ctx.allocator);
        branch_refinements[i] = try state.refinements.clone(ctx.allocator);
        branch_created[i] = .empty;
        branch_modified[i] = .empty;
        branch_early_returns[i] = .empty;
    }

    // Deferred cleanup
    defer {
        inline for (0..num_cases) |i| {
            clear_results_list(branch_results[i], ctx.allocator);
            branch_refinements[i].deinit();
            branch_created[i].deinit(ctx.allocator);
            branch_modified[i].deinit(ctx.allocator);
            // Don't deinit the Refinements in early_returns - they've been transferred to parent
            branch_early_returns[i].deinit(ctx.allocator);
        }
    }

    // Build states and execute each branch
    var branch_states: [num_cases]State = undefined;
    inline for (0..num_cases) |i| {
        branch_states[i] = State{
            .ctx = ctx,
            .results = branch_results[i],
            .refinements = &branch_refinements[i],
            .return_gid = return_gid,
            .base_gid = state.base_gid,
            .created_gids = &branch_created[i],
            .modified_gids = &branch_modified[i],
            .branch_returns = &branch_returns[i],
            .early_returns = &branch_early_returns[i],
        };
    }

    // Save ctx.meta before branches execute (they modify it via dbg_stmt)
    // The merge should use the meta at the switch_br, not inside a branch
    const saved_meta = ctx.meta;
    const saved_trace = ctx.captureTrace();

    // Execute all branches
    if (known_case_index == null) ctx.unknown_branches += 1;
    inline for (0..num_cases) |i| {
        if (known_case_index == null or known_case_index.? == i) {
            try case_fns[i](branch_states[i]);
        } else branch_returns[i] = true; // leave it out of the merge
    }

    // Restore ctx.meta for the merge - errors should point to the switch_br location
    ctx.restoreExecutionPoint(saved_meta, saved_trace);

    // Record base_len BEFORE creating void - branches may have created entities at same indices
    const branch_base_len: Gid = @intCast(state.refinements.list.items.len);

    const path_end: ?PathEnd = if (known_case_index) |case|
        endOfKnownBranch(ends.?[case], branch_states[case])
    else if (ends) |branch_ends| endOfBranches(branch_ends, &branch_states) else null;

    // Check if ALL switch branches are unreachable (returned or noreturn)
    var all_branches_unreachable = ends == null and known_case_index == null;
    inline for (0..num_cases) |i| {
        if (!tag.branchIsUnreachable(branch_states[i])) {
            all_branches_unreachable = false;
            break;
        }
    }

    // If all branches are unreachable, mark switch result as noreturn and propagate to parent
    if (all_branches_unreachable) {
        results[index].refinement = try state.refinements.appendEntity(.{ .noreturn = {} });
        // Also propagate to parent's branch_returns if available
        if (state.branch_returns) |br| {
            br.* = true;
        }
    } else {
        // Mark the switch instruction as void
        results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });
    }

    // Merge all branches using splatMerge
    // Pass null for merge_base_gid - regular branch merges should merge all entities
    // Pass branch_base_len so splatMerge knows which entities existed before branches
    // Pass state.copied_gids to track copyTo destinations across nested merges
    try tag.splatMerge(.switch_br, results, ctx, state.refinements, &branch_states, null, branch_base_len, state.copied_gids);

    // Propagate early_returns to parent if tracking (ownership transfer)
    if (state.early_returns) |parent_early| {
        inline for (0..num_cases) |i| {
            try addEarlyReturns(parent_early, ctx.allocator, branch_early_returns[i].items, branch_base_len);
        }
    } else {
        // No parent tracking - free the Refinements
        inline for (0..num_cases) |i| {
            for (branch_early_returns[i].items) |s| {
                s.refinements.deinit();
                ctx.allocator.destroy(s.refinements);
            }
        }
    }

    // Propagate created/modified GIDs to parent's lists if tracking
    if (state.created_gids) |parent_created| {
        inline for (0..num_cases) |i| {
            try parent_created.appendSlice(ctx.allocator, branch_created[i].items);
        }
    }
    if (state.modified_gids) |parent_modified| {
        inline for (0..num_cases) |i| {
            try parent_modified.appendSlice(ctx.allocator, branch_modified[i].items);
        }
    }
    return path_end;
}

/// Execute a loop_switch_br (labeled switch with continue :state support).
/// Uses worklist-based fixed-point iteration to properly track state across dispatches.
pub fn loop_switch_br(
    state: State,
    comptime index: usize,
    comptime case_fns: anytype,
) !void {
    const ctx = state.ctx;
    const results = state.results;
    const return_gid = state.return_gid;
    const allocator = ctx.allocator;

    const num_cases = case_fns.len;
    const MAX_ITERATIONS = 10000;

    // Worklist item: case index + heap-allocated refinements
    const WorkItem = struct {
        case_idx: usize,
        refinements: *Refinements,
        results: []Inst,
    };

    // Key for convergence tracking: (case_index, state_hash)
    const SeenKey = struct { case: usize, hash: u64 };

    // Track seen (case_index, state_hash) for convergence
    var seen_hashes = std.AutoHashMap(SeenKey, void).init(allocator);
    defer seen_hashes.deinit();

    // Worklist of cases to execute
    var worklist: std.ArrayListUnmanaged(WorkItem) = .empty;
    defer {
        // Clean up any remaining worklist items
        for (worklist.items) |item| {
            clear_results_list(item.results, allocator);
            item.refinements.deinit();
            allocator.destroy(item.refinements);
        }
        worklist.deinit(allocator);
    }

    // Terminal states for merge (cases that exited without dispatching)
    var terminal_states: std.ArrayListUnmanaged(State) = .empty;
    defer {
        for (terminal_states.items) |s| {
            clear_results_list(s.results, allocator);
            s.refinements.deinit();
            allocator.destroy(s.refinements);
        }
        terminal_states.deinit(allocator);
    }

    // Accumulated early returns from all case executions
    var all_early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer all_early_returns.deinit(allocator);

    // Track GIDs created by copyTo across nested merges (cond_br inside cases)
    // This allows orphan detection to skip stale copies of allocations
    var copied_gids = std.AutoHashMap(Refinements.Gid, void).init(allocator);
    defer copied_gids.deinit();

    // Save ctx.meta before execution
    const saved_meta = ctx.meta;
    const saved_trace = ctx.captureTrace();

    // Start with entry case (case 0) and cloned state
    const entry_refinements = try allocator.create(Refinements);
    entry_refinements.* = try state.refinements.clone(allocator);
    const entry_results = try clone_results_list(results, allocator);
    try worklist.append(allocator, .{
        .case_idx = 0,
        .refinements = entry_refinements,
        .results = entry_results,
    });

    // Fixed-point iteration
    var iteration: usize = 0;
    while (worklist.items.len > 0 and iteration < MAX_ITERATIONS) : (iteration += 1) {
        const item = worklist.pop().?;
        const case_idx = item.case_idx;

        if (iteration >= max_known_runs * num_cases) tag.splatForgetValues(item.refinements);

        // Hash state for convergence detection
        const state_hash = item.refinements.hash();

        // Check if we've seen this (case, state) before
        const key = SeenKey{ .case = case_idx, .hash = state_hash };
        if (seen_hashes.contains(key)) {
            // Already processed - clean up and skip
            clear_results_list(item.results, allocator);
            item.refinements.deinit();
            allocator.destroy(item.refinements);
            continue;
        }
        try seen_hashes.put(key, {});

        // Set up dispatch tracking
        var dispatch_target: ?usize = null;

        // Create tracking lists for this execution
        var case_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
        defer case_created.deinit(allocator);
        var case_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
        defer case_modified.deinit(allocator);
        var case_returns: bool = false;
        var case_early_returns: std.ArrayListUnmanaged(State) = .empty;

        // Build state for this case execution
        const case_state = State{
            .ctx = ctx,
            .results = item.results,
            .refinements = item.refinements,
            .return_gid = return_gid,
            .base_gid = state.base_gid,
            .created_gids = &case_created,
            .modified_gids = &case_modified,
            .branch_returns = &case_returns,
            .early_returns = &case_early_returns,
            .dispatch_target = &dispatch_target,
            .copied_gids = &copied_gids,
        };

        // Execute the matching case using inline for
        inline for (0..num_cases) |i| {
            if (i == case_idx) {
                try case_fns[i](case_state);
            }
        }

        // Collect early returns
        try all_early_returns.appendSlice(allocator, case_early_returns.items);
        case_early_returns.deinit(allocator);

        // Propagate created/modified GIDs to parent
        if (state.created_gids) |parent_created| {
            try parent_created.appendSlice(allocator, case_created.items);
        }
        if (state.modified_gids) |parent_modified| {
            try parent_modified.appendSlice(allocator, case_modified.items);
        }

        if (dispatch_target) |target| {
            // Case dispatched to another case - add to worklist with current state
            // Clone the state for the next case
            const next_refinements = try allocator.create(Refinements);
            next_refinements.* = try item.refinements.clone(allocator);
            const next_results = try clone_results_list(item.results, allocator);
            try worklist.append(allocator, .{
                .case_idx = target,
                .refinements = next_refinements,
                .results = next_results,
            });
            // Clean up current item (state transferred to worklist)
            clear_results_list(item.results, allocator);
            item.refinements.deinit();
            allocator.destroy(item.refinements);
        } else {
            // Case terminated (br out or fell through) - save as terminal state
            try terminal_states.append(allocator, State{
                .ctx = ctx,
                .results = item.results,
                .refinements = item.refinements,
                .return_gid = return_gid,
                .base_gid = state.base_gid,
            });
        }
    }

    // Restore ctx.meta for the merge
    ctx.restoreExecutionPoint(saved_meta, saved_trace);

    // Record base_len BEFORE creating void
    const branch_base_len: Gid = @intCast(state.refinements.list.items.len);

    // Mark the switch instruction as void
    results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });

    // Merge all terminal states
    if (terminal_states.items.len > 0) {
        try tag.splatMerge(.loop_switch_br, results, ctx, state.refinements, terminal_states.items, null, branch_base_len, &copied_gids);

        // Also merge result slots that exist in terminal states but not in main results.
        // This handles entities created inside switch cases (e.g., allocations).
        for (results, 0..) |*result, result_idx| {
            if (result.refinement != null) continue; // Already handled by splatMerge

            // Check if any terminal state has a refinement for this slot
            var any_has_refinement = false;
            for (terminal_states.items) |ts| {
                if (ts.results[result_idx].refinement != null) {
                    any_has_refinement = true;
                    break;
                }
            }
            if (!any_has_refinement) continue;

            // Copy refinement from first terminal state that has it, then merge all
            for (terminal_states.items) |ts| {
                if (ts.results[result_idx].refinement) |gid| {
                    // Recursively copy the entire entity structure (including nested entities)
                    const ref = ts.refinements.at(gid).*;
                    result.refinement = try Refinements.Refinement.copyTo(
                        ref,
                        ts.refinements,
                        state.refinements,
                    );
                    break;
                }
            }

            // Now merge this slot across all terminal states
            try tag.splatMergeByGid(.loop_switch_br, state.refinements, result.refinement.?, ctx, terminal_states.items, result_idx, branch_base_len);
        }
    }

    // Propagate early_returns to parent
    if (state.early_returns) |parent_early| {
        try addEarlyReturns(parent_early, allocator, all_early_returns.items, branch_base_len);
    } else {
        for (all_early_returns.items) |s| {
            s.refinements.deinit();
            allocator.destroy(s.refinements);
        }
    }
}

/// Execute a loop body with fixed-point iteration until convergence.
/// The body is executed repeatedly until analysis state stabilizes or
/// a cycle is detected. All iteration states are merged at the end.
pub fn loop(
    state: State,
    comptime index: usize,
    comptime body_fn: fn (State) anyerror!void,
) !void {
    return runLoop(state, index, body_fn, null, false, null);
}

/// An argument of a call that points to a whole variable, if these arguments of the caller do.
pub const WholeArg = struct { arg: usize, if_whole: []const usize = &.{} };

/// Tells the next `call` which of its arguments point to a whole variable. The others can point to an
/// element, which the called function can't know.
pub fn passWhole(state: State, comptime args: []const WholeArg) void {
    inline for (args) |whole| {
        if (areWhole(state, whole.if_whole)) state.ctx.passed_whole.set(whole.arg);
    }
}

fn areWhole(state: State, args: []const usize) bool {
    for (args) |arg| if (!state.ctx.whole_args.isSet(arg)) return false;
    return true;
}

/// Execute a loop that is known to run at least once. `exit` is the `br` that ends it when its condition is
/// false. Codegen proves that every write to an array in it covers the whole array, because the state of
/// the elements after one run counts for all of them. For arrays that the function gets as an argument,
/// that is only true if each of `args` points to a whole variable.
pub fn filling_loop(
    state: State,
    comptime index: usize,
    comptime exit: usize,
    comptime args: []const usize,
    comptime body_fn: fn (State) anyerror!void,
) !void {
    return runLoop(state, index, body_fn, null, false, if (areWhole(state, args)) exit else null);
}

/// Execute a loop that is known to end after `runs` runs, unless something in it leaves the loop.
/// `counted_cond_br` takes the exit when it is reached once more after the last run.
pub fn counted_loop(
    state: State,
    comptime index: usize,
    comptime runs: usize,
    comptime bases: []const usize,
    comptime body_fn: fn (State) anyerror!void,
) !void {
    // A single run would count as one over all elements if they share an entity
    const is_exact = for (bases) |base| {
        if (hasMergedElements(state, base)) break false;
    } else true;
    return runLoop(state, index, body_fn, if (is_exact) runs else null, false, null);
}

/// A loop over the elements of a slice. It is a counted loop if the slice has a known length.
/// `same_length` and `others` are what the loop indexes with its counter. The first ones are proven
/// to have as many elements as the slice.
pub fn slice_loop(
    state: State,
    comptime index: usize,
    comptime slice: usize,
    comptime same_length: []const usize,
    comptime others: []const usize,
    comptime body_fn: fn (State) anyerror!void,
) !void {
    // A single run would count as one over all elements if they share an entity
    const runs = if (hasMergedElements(state, slice)) null else runsOver(state, slice);
    if (runs == null or !refersToSample(state, slice) or runs.? < Refinements.sample_len) {
        return runLoop(state, index, body_fn, runs, false, null);
    }

    // The last run stands for the rest of the slice. That can only be the rest of another sampled
    // array if both are equally long.
    const is_exact = for (same_length) |base| {
        if (state.results[base].refinement == null) break false; // is only made in the loop
        if (hasMergedElements(state, base)) break false;
        if (refersToSample(state, base) and runsOver(state, base) != runs) break false; // a part of it
    } else for (others) |base| {
        if (state.results[base].refinement == null) break false; // is only made in the loop
        if (refersToSample(state, base)) break false;
    } else true;
    return runLoop(state, index, body_fn, if (is_exact) runs else null, is_exact, null);
}

/// A loop with as many runs as the arrays in `same_length` have elements, which are more than CLR
/// tracks. `others` is what else the loop indexes with its counter.
pub fn sampled_loop(
    state: State,
    comptime index: usize,
    comptime same_length: []const usize,
    comptime others: []const usize,
    comptime body_fn: fn (State) anyerror!void,
) !void {
    const is_exact = for (same_length) |base| {
        if (state.results[base].refinement == null) break false; // is only made in the loop
        if (!refersToSample(state, base) or hasMergedElements(state, base)) break false;
    } else for (others) |base| {
        if (state.results[base].refinement == null) break false; // is only made in the loop
        if (refersToSample(state, base)) break false;
    } else true;
    return runLoop(state, index, body_fn, if (is_exact) Refinements.sample_len else null, is_exact, null);
}

/// Whether a loop that indexes these globals with its counter can be run once per element. The lists
/// are like those of `sampled_loop`, but hold the addresses of globals. `is_sampled` is false if every
/// run uses an element of its own.
pub fn globalsFitLoop(state: State, comptime same_length: []const u32, comptime others: []const u32, comptime is_sampled: bool) bool {
    for (same_length) |ip_idx| {
        const gid = state.refinements.getGlobal(ip_idx) orelse continue; // a constant table, which never changes
        if (gidHasMergedElements(state, gid)) return false;
        if (is_sampled and !gidRefersToSample(state, gid)) return false;
    }
    for (others) |ip_idx| {
        const gid = state.refinements.getGlobal(ip_idx) orelse continue; // a constant table, which never changes
        if (gidHasMergedElements(state, gid)) return false;
        if (is_sampled and gidRefersToSample(state, gid)) return false;
    }
    return true;
}

/// Whether this is, or can refer to, an array with more elements than CLR tracks.
fn refersToSample(state: State, base: usize) bool {
    return gidRefersToSample(state, state.results[base].refinement.?); // checked by the caller
}

fn gidRefersToSample(state: State, gid: Gid) bool {
    const members: []const Refinements.Refinement.PointerInfo = switch (state.refinements.at(gid).*) {
        .pointer => |*p| (&p.info)[0..1],
        .pointer_union => |p| p.members,
        else => return isSample(state, gid),
    };
    for (members) |member| if (isSample(state, member.to)) return true;
    return false;
}

fn isSample(state: State, gid: Gid) bool {
    const ref = state.refinements.at(gid);
    return ref.* == .@"struct" and ref.@"struct".is_sample;
}

/// Longer loops aren't run exactly. No array with more elements is tracked element by element.
const max_counted_runs = 16;

/// The length of a slice, if it is known and small enough for a counted loop.
fn runsOver(state: State, slice: usize) ?usize {
    const members: []const Refinements.Refinement.PointerInfo = switch (state.refinements.at(state.results[slice].refinement.?).*) {
        .pointer => |*p| (&p.info)[0..1],
        .pointer_union => |p| p.members,
        else => return null, // e.g. an integer cast to a pointer, which has no length
    };
    if (members.len == 0) return null; // nothing is known about it
    const first: ?usize = if (members[0].empty) 0 else members[0].len;
    for (members[1..]) |member| {
        if ((if (member.empty) 0 else member.len) != first) return null; // depends on the path
        if (isSample(state, member.to) != isSample(state, members[0].to)) return null; // the same number means another length
    }
    const len = first orelse return null; // unknown
    return if (len <= max_counted_runs) len else null;
}

/// Whether this is, or can refer to, an array whose elements CLR can't tell apart.
fn hasMergedElements(state: State, base: usize) bool {
    return gidHasMergedElements(state, state.results[base].refinement orelse return false); // is only made in the loop
}

fn gidHasMergedElements(state: State, gid: Gid) bool {
    const members: []const Refinements.Refinement.PointerInfo = switch (state.refinements.at(gid).*) {
        .pointer => |*p| (&p.info)[0..1],
        .pointer_union => |p| p.members,
        else => return isMergedArray(state, gid),
    };
    for (members) |member| if (isMergedArray(state, member.to)) return true;
    return false;
}

fn isMergedArray(state: State, gid: Gid) bool {
    const ref = state.refinements.at(gid);
    if (ref.* != .@"struct") return false; // had no separate elements to begin with
    return ref.@"struct".is_array and !ref.@"struct".hasSeparateElements();
}

/// Record how many elements a slice has.
pub fn setSliceLength(state: State, slice: usize, len: usize) void {
    tag.setPartLength(state.refinements, state.results[slice].refinement.?, len);
}

/// Record that a slice covers a whole array with more elements than CLR tracks.
pub fn setSampledLength(state: State, slice: usize) void {
    const gid = state.results[slice].refinement.?;
    tag.setLength(state.refinements, gid, if (refersToSample(state, slice)) Refinements.sample_len else null);
}

/// Keep only a sample of an array that was made with all its elements.
pub fn setSampled(state: State, array_inst: usize) !void {
    try tag.sampleElements(state.refinements, state.results[array_inst].refinement.?);
}

/// A pointer is cast so that it covers another number of elements, which isn't known in lib/.
pub fn mergeElements(state: State, pointer: usize) void {
    const gid = state.results[pointer].refinement orelse return; // not tracked, like in `Bitcast`
    tag.collapsePointedToArrays(state.refinements, gid);
}

/// A constant slice of a global doesn't start with the first element, or covers a part of a sampled
/// array. The elements that it is about to be used with can't be told apart.
pub fn mergeGlobalElements(state: State, comptime ip_idx: u32) void {
    tag.collapsePointedToArrays(state.refinements, state.refinements.getGlobal(ip_idx).?); // codegen registers it
}

/// Give a value that was loaded as an array of `len` elements that many. If they come from a sampled
/// array, not all of them were tracked, so they can't be told apart.
pub fn setLoadedLength(state: State, load_inst: usize, len: usize) !void {
    const gid = state.results[load_inst].refinement.?;
    if (!isSample(state, gid)) return;
    try tag.shareElements(state.refinements, gid, len);
}

/// Record how many elements an allocated slice has. `call` returned it in an error union.
pub fn setAllocatedLength(state: State, call_inst: usize, len: usize) void {
    const result = state.refinements.at(state.results[call_inst].refinement.?).errorunion; // from the function type
    tag.setLength(state.refinements, result.to, len);
}

/// Something other than a store of a whole slice can change the length of the slice that `pointer` points to.
pub fn forgetSliceLength(state: State, pointer: tag.Src) void {
    const pointer_gid = switch (pointer) {
        .inst => |inst| state.results[inst].refinement.?,
        .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return, // a constant
        .fnptr => return, // not a slice
    };
    switch (state.refinements.at(pointer_gid).*) {
        .pointer => |p| tag.forgetLength(state.refinements, p.info.to),
        .pointer_union => |p| for (p.members) |member| tag.forgetLength(state.refinements, member.to),
        else => {}, // e.g. an integer cast to a pointer, which refers to nothing
    }
}

/// `runs` is null unless the number of runs is known. With `has_rest_run`, run 2 stands for all that
/// follow.
fn runLoop(
    state: State,
    comptime index: usize,
    comptime body_fn: fn (State) anyerror!void,
    runs: ?usize,
    has_rest_run: bool,
    /// Isn't taken before the first run
    exit: ?usize,
) !void {
    const ctx = state.ctx;
    const results = state.results;
    const return_gid = state.return_gid;
    const allocator = ctx.allocator;

    const MAX_ITERATIONS = 10000;

    // The loop's exit block is at index-1 (loops are always inside an outer block)
    // Pattern: block @N { loop @N+1 { ... br @N ... } }
    const exit_block_idx = index - 1;

    // Push loop frame onto context's loop_stack (with pre-loop refinements snapshot)
    var loop_frame = try Context.LoopFrame.init(allocator, state.refinements);
    loop_frame.block_idx = exit_block_idx;
    try ctx.loop_stack.append(allocator, loop_frame);

    // Track seen states by hash for convergence/cycle detection
    var seen_hashes = std.AutoHashMap(u64, usize).init(allocator);
    defer seen_hashes.deinit();

    // Accumulate iteration states for merging
    var iteration_states: std.ArrayListUnmanaged(State) = .empty;
    defer {
        for (iteration_states.items) |iter_state| {
            clear_results_list(iter_state.results, allocator);
            iter_state.refinements.deinit();
            allocator.destroy(iter_state.refinements);
        }
        iteration_states.deinit(allocator);
    }

    // Current refinements for iteration - starts as clone of input, updated after each iteration
    var current_refinements_ptr = try allocator.create(Refinements);
    current_refinements_ptr.* = try state.refinements.clone(allocator);
    defer {
        current_refinements_ptr.deinit();
        allocator.destroy(current_refinements_ptr);
    }

    // Fixed-point iteration
    var iteration: usize = 0;
    while (iteration < MAX_ITERATIONS) : (iteration += 1) {
        // Clone results and refinements for this iteration (from current state)
        const iter_results = try clone_results_list(results, allocator);
        var iter_refinements_ptr = try allocator.create(Refinements);
        iter_refinements_ptr.* = try current_refinements_ptr.clone(allocator);

        // Track if this iteration completes (repeat was executed)
        var loop_completed: bool = false;

        // Create GID tracking lists for this iteration
        var iter_created: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
        defer iter_created.deinit(allocator);
        var iter_modified: std.ArrayListUnmanaged(Refinements.Gid) = .empty;
        defer iter_modified.deinit(allocator);

        // Track if this iteration returns
        var iter_returns: bool = false;

        // Create branch-local early_returns list
        var iter_early_returns: std.ArrayListUnmanaged(State) = .empty;

        // Build state for this iteration
        const iter_state = State{
            .ctx = ctx,
            .results = iter_results,
            .refinements = iter_refinements_ptr,
            .return_gid = return_gid,
            .base_gid = state.base_gid,
            .created_gids = &iter_created,
            .modified_gids = &iter_modified,
            .branch_returns = &iter_returns,
            .early_returns = &iter_early_returns,
            .loop_completed = &loop_completed,
        };

        if (runs == null and iteration >= max_known_runs) tag.splatForgetValues(iter_refinements_ptr);

        const is_rest = has_rest_run and iteration == Refinements.sample_len - 1;
        if (runs != null) try iter_refinements_ptr.counted_runs.append(allocator, .{ .loop = index, .run = if (is_rest) Refinements.rest_run else iteration });

        // Execute loop body
        const frame_index = ctx.loop_stack.items.len - 1; // a nested loop can move the frames
        ctx.loop_stack.items[frame_index].impossible_exit = if (iteration == 0) exit else null;
        try body_fn(iter_state);

        // If body didn't complete (early return/break), exit iteration loop
        const is_last_run = runs != null and (iteration == runs.? or iter_returns);
        if (!loop_completed or is_last_run) {
            // Propagate early_returns to parent
            if (state.early_returns) |parent_early| {
                try addEarlyReturns(parent_early, allocator, iter_early_returns.items, @intCast(state.refinements.list.items.len));
            } else {
                for (iter_early_returns.items) |s| {
                    s.refinements.deinit();
                    allocator.destroy(s.refinements);
                }
            }
            iter_early_returns.deinit(allocator);

            // Clean up this iteration's state (not added to iteration_states)
            clear_results_list(iter_results, allocator);
            iter_refinements_ptr.deinit();
            allocator.destroy(iter_refinements_ptr);
            break;
        }

        // Hash post-iteration analysis state for convergence detection
        const hash = iter_refinements_ptr.hash();

        // Check for convergence or cycle. A counted loop goes on, because another run uses other elements.
        if (runs == null and seen_hashes.contains(hash)) {
            // Seen this state before - converged or cycle detected
            // Propagate early_returns and clean up
            if (state.early_returns) |parent_early| {
                try addEarlyReturns(parent_early, allocator, iter_early_returns.items, @intCast(state.refinements.list.items.len));
            } else {
                for (iter_early_returns.items) |s| {
                    s.refinements.deinit();
                    allocator.destroy(s.refinements);
                }
            }
            iter_early_returns.deinit(allocator);

            // Clean up this iteration (duplicate state, don't add)
            clear_results_list(iter_results, allocator);
            iter_refinements_ptr.deinit();
            allocator.destroy(iter_refinements_ptr);
            break;
        }

        // Record hash and save iteration state
        try seen_hashes.put(hash, iteration);

        // A function that the loop calls can set a part of a global array, which codegen doesn't see
        if (exit != null and iteration == 0 and tag.splatDefinesGlobals(state.refinements, iter_refinements_ptr)) {
            const results_before = try allocator.dupe(Inst, results);
            const refinements_before = try allocator.create(Refinements);
            refinements_before.* = try state.refinements.clone(allocator);
            const frame = &ctx.loop_stack.items[frame_index];
            const states = try frame.br_states.getOrPut(allocator, exit_block_idx);
            if (!states.found_existing) states.value_ptr.* = .empty;
            try states.value_ptr.append(allocator, .{ .results = results_before, .refinements = refinements_before });
        }

        // The function can return in every iteration, and the last one may only take the exit.
        // Merging uses only what existed before the function, so GIDs from this iteration don't matter.
        if (state.early_returns) |parent_early| {
            try addEarlyReturns(parent_early, allocator, iter_early_returns.items, @intCast(state.refinements.list.items.len));
        } else for (iter_early_returns.items) |s| {
            s.refinements.deinit();
            allocator.destroy(s.refinements);
        }
        iter_early_returns.deinit(allocator);

        // Propagate created/modified GIDs to parent
        if (state.created_gids) |parent_created| {
            try parent_created.appendSlice(allocator, iter_created.items);
        }
        if (state.modified_gids) |parent_modified| {
            try parent_modified.appendSlice(allocator, iter_modified.items);
        }

        // Save iteration state for final merge - clear dangling pointers
        // (the local variables iter_created, iter_modified, iter_returns go out of scope)
        const saved_state = State{
            .ctx = ctx,
            .results = iter_results,
            .refinements = iter_refinements_ptr,
            .return_gid = return_gid,
            // Clear pointers to avoid dangling references
            .created_gids = null,
            .modified_gids = null,
            .branch_returns = null,
            .early_returns = null,
            .loop_completed = null,
        };
        try iteration_states.append(allocator, saved_state);

        // Update current_refinements for next iteration (use this iteration's output as next input)
        current_refinements_ptr.deinit();
        current_refinements_ptr.* = try iter_refinements_ptr.clone(allocator);
        if (runs != null) _ = current_refinements_ptr.counted_runs.pop();
    }

    // Pop loop frame and collect br_states for merge
    var frame = ctx.loop_stack.pop().?;
    defer frame.deinit(allocator);

    // Record base_len BEFORE creating void
    const branch_base_len: Gid = @intCast(state.refinements.list.items.len);

    // Mark the loop instruction as void (loops have noreturn result type in AIR)
    results[index].refinement = try state.refinements.appendEntity(.{ .void = {} });

    // Collect all states for merge: br_states (loop exits) at index 0, then iteration states
    // Index 0 = "null case" (loop didn't run / broke out early) - important for memory_safety merge
    var all_states: std.ArrayListUnmanaged(State) = .empty;
    defer all_states.deinit(allocator);

    // Add br_states FIRST (index 0) - these are states captured when br targeted this loop's exit block
    // This is the "null case" - the state when the loop exits without running or breaks early
    if (frame.br_states.get(exit_block_idx)) |br_state_list| {
        for (br_state_list.items) |br_state| {
            // Convert BrState to State for merge
            const br_as_state = State{
                .ctx = ctx,
                .results = br_state.results,
                .refinements = br_state.refinements,
                .return_gid = return_gid,
                .created_gids = null,
                .modified_gids = null,
                .branch_returns = null,
                .early_returns = null,
                .loop_completed = null,
            };
            try all_states.append(allocator, br_as_state);
        }
    }

    // NOTE: iteration_states are NOT included in the merge.
    // For undefined_safety: only exit paths (br_states) matter - iteration states are intermediate
    // For memory_safety: exit paths reflect any state changes from loop body (frees, etc.)
    // Iteration states represent "loop continues" not "loop exits" - merging them causes false positives

    // Merge exit states only (br_states)
    if (all_states.items.len > 0) {
        try tag.splatMerge(.loop, results, ctx, state.refinements, all_states.items, null, branch_base_len, state.copied_gids);
    }
}

// =============================================================================
// Results list management
// =============================================================================

pub fn make_results_list(allocator: std.mem.Allocator, count: usize) error{OutOfMemory}![]Inst {
    const list = try allocator.alloc(Inst, count);
    for (list) |*inst| {
        inst.* = .{};
    }
    return list;
}

pub fn clear_results_list(list: []Inst, allocator: std.mem.Allocator) void {
    allocator.free(list);
}

/// Hand over the early returns of a branch or loop body. `shared_len` is the length that the parent's table had when
/// it was cloned for it.
fn addEarlyReturns(parent: *std.ArrayListUnmanaged(State), allocator: std.mem.Allocator, nested: []const State, shared_len: Gid) !void {
    for (nested) |early_return| {
        var added = early_return;
        added.shared_len = @min(early_return.shared_len, shared_len);
        try parent.append(allocator, added);
    }
}

/// Free all Refinements in the early_returns list and the list itself.
/// Called at function end after merging.
pub fn freeEarlyReturns(early_returns: *std.ArrayListUnmanaged(State), allocator: std.mem.Allocator) void {
    for (early_returns.items) |s| {
        s.refinements.deinit();
        allocator.destroy(s.refinements);
    }
    early_returns.deinit(allocator);
}

pub fn clone_results_list(list: []Inst, allocator: std.mem.Allocator) error{OutOfMemory}![]Inst {
    const new_list = try allocator.alloc(Inst, list.len);
    @memcpy(new_list, list);
    return new_list;
}

// =============================================================================
// Refinement helpers
// =============================================================================

/// Overwrite an instruction with a new refinement. Creates new entity regardless of prior state.
/// Call this in tag handlers before splat() so analyses can set their respective fields.
/// For conditional keep-of-previous-value semantics, use merge (not yet implemented).
/// For structs, takes ownership of the fields slice (caller must allocate fresh fields).
pub fn clobberInst(refinements: *Refinements, results: []Inst, index: usize, value: Refinement) !Gid {
    const gid = try refinements.appendEntity(value);
    results[index].refinement = gid;
    return gid;
}

// =============================================================================
// Function lifecycle
// =============================================================================

/// Merge all early returns into the return slot before function finalization.
/// Each early_return is a full state snapshot at a return point.
/// Merging produces "conflicting" state when different return paths have
/// different defined/undefined states.
/// Only merges entities with GID < base_gid (caller-owned entities like arguments).
/// Callee-owned entities (return values, locals) are skipped since different
/// return paths naturally have different values for them.
pub fn mergeEarlyReturns(state: State) !void {
    const early_returns = state.early_returns orelse return;
    if (early_returns.items.len == 0) return;

    try tag.splatMergeEarlyReturns(
        state.results,
        state.ctx,
        state.refinements,
        early_returns.items,
        state.base_gid,
    );
}

const debug = core.debug_mode;

pub fn onFinish(state: State) !void {
    try tag.splatFinish(state.results, state.ctx, state.refinements, state.return_gid, localsAreStale(state));
}

/// Whether the function's own table describes no path that exists at runtime: it
/// returned only from nested blocks, e.g. out of a while (true), or a null check or a called function
/// exited the program. Locals are then left as they were before those blocks ran. ret_safe has already checked
/// them on each path; ret_load doesn't, so functions using ret_ptr are never exempt.
fn localsAreStale(state: State) bool {
    const early_returns = state.early_returns orelse return false; // not tracked
    if (tag.hasFinalReturn(state.results)) return false;
    if (early_returns.items.len > 0) return true;
    return for (state.results, 0..) |inst, i| {
        const inst_tag = inst.inst_tag orelse {
            // A call, or not reached. The compiler knows about some calls that they don't return.
            const gid = inst.refinement orelse continue;
            if (state.refinements.at(gid).* != .noreturn) continue;
            // Nothing follows a switch without a case that goes on, if it is the last instruction
            if (i + 1 == state.results.len) break true;
            const next_tag = state.results[i + 1].inst_tag orelse break true;
            if (next_tag != .unreach) break true;
            continue;
        };
        if (inst_tag == .cond_br and inst_tag.cond_br.condition_idx == null) break true; // see null_check_br
    } else false;
}

/// Assert all refinements are valid (non-null for all results that have one).
/// Accesses each refinement to trigger Zig's bounds checking if invalid.
pub fn assertAllValid(refinements: *Refinements, results: []const Inst) void {
    for (results) |inst| {
        if (inst.refinement) |idx| {
            _ = refinements.list.items[idx]; // Zig's bounds checking handles invalid indices
        }
    }
}

// =============================================================================
// Tests
// =============================================================================

test "a recursion is followed further if something is known at each level" {
    var buffer: [64]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = Context.init(std.testing.allocator, &discarding.writer);
    defer ctx.deinit();
    const function: *const u8 = &buffer[0];
    const other: *const u8 = &buffer[1];

    for (0..max_blind_levels) |_| {
        try std.testing.expect(!recursesTooDeep(&ctx, function));
        try startCall(&ctx, function);
        try startCall(&ctx, other); // functions can also call each other
        ctx.unknown_branches += 1;
    }
    try std.testing.expect(recursesTooDeep(&ctx, function));
    ctx.known_branches += 1;
    for (max_blind_levels..max_recursive_calls + 1) |_| {
        try std.testing.expect(!recursesTooDeep(&ctx, function));
        try startCall(&ctx, function);
        ctx.known_branches += 1;
        ctx.unknown_branches += 1;
    }
    try std.testing.expect(recursesTooDeep(&ctx, function));
    // The limit is for all calls together, so returning from some doesn't allow more
    for (0..100) |_| _ = ctx.active_calls.pop();
    try std.testing.expect(recursesTooDeep(&ctx, function));
    try std.testing.expectEqual(@as(?usize, 0), ctx.cut_recursion);
}

test "a recursion without unknown branches has no limit" {
    var buffer: [64]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = Context.init(std.testing.allocator, &discarding.writer);
    defer ctx.deinit();

    for (0..2 * max_recursive_calls) |_| {
        try std.testing.expect(!recursesTooDeep(&ctx, &buffer));
        try startCall(&ctx, &buffer);
        ctx.known_branches += 1;
    }
}

/// Test helper to create a State for testing
fn testState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
    };
}

fn loopSwitchAllocCase0(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .loop_switch_br = .{ .case_index = 0, .num_cases = 1, .loop_switch_inst = 2 } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
}

test "loop_switch imports branch-only pointer result target instead of preserving colliding gid" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);
    try Inst.loop_switch_br(state, 2, .{loopSwitchAllocCase0});

    const ptr_gid = results[1].refinement.?;
    const ptr_ref = refinements.at(ptr_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(ptr_ref.*));
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(ptr_ref.pointer.info.to).*));
}

fn calleeWithBreak(ctx_ptr: *Context, refinements: *Refinements, return_gid: Gid, _: []const Gid) anyerror!Gid {
    const results = try make_results_list(ctx_ptr.allocator, 2);
    defer clear_results_list(results, ctx_ptr.allocator);
    var exits: bool = false;
    var state = testState(ctx_ptr, results, refinements);
    state.branch_returns = &exits;
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.apply(state, 1, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    // The break stays in this function, so it doesn't leave the loop of the caller
    try std.testing.expect(!exits);
    // Loops are numbered per function as well
    try std.testing.expectEqual(0, refinements.counted_runs.items.len);
    return return_gid;
}

fn loopBodyThatCalls(state: State) anyerror!void {
    try state.refinements.counted_runs.append(state.ctx.allocator, .{ .loop = 1, .run = 4 });
    try Inst.call(state, 2, calleeWithBreak, .{ .void = {} }, &.{}, "test.callee");
    try std.testing.expectEqual(4, state.refinements.currentRun(1));
    const frames = state.ctx.loop_stack.items;
    try std.testing.expectEqual(1, frames.len);
    try std.testing.expectEqual(0, frames[0].br_states.count());
}

test "a break in a called function doesn't leave the loop of the caller with the same block index" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.loop(state, 1, loopBodyThatCalls);
    try std.testing.expectEqual(0, ctx.loop_stack.items.len);
}

const returning_loop = struct {
    var iterations: usize = 0;

    /// Returns in the first iteration, and only leaves the loop in the second
    fn body(state: State) anyerror!void {
        iterations += 1;
        if (iterations == 2) return;
        try state.early_returns.?.append(state.ctx.allocator, .{
            .ctx = state.ctx,
            .results = state.results,
            .refinements = refs: {
                const returned = try state.ctx.allocator.create(Refinements);
                returned.* = try state.refinements.clone(state.ctx.allocator);
                break :refs returned;
            },
            .return_gid = state.return_gid,
        });
        state.loop_completed.?.* = true;
    }
};

test "a return in an iteration that isn't the last is kept" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer freeEarlyReturns(&early_returns, allocator);

    var state = testState(&ctx, results, &refinements);
    state.early_returns = &early_returns;
    returning_loop.iterations = 0;
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.loop(state, 1, returning_loop.body);
    try std.testing.expectEqual(2, returning_loop.iterations);
    try std.testing.expectEqual(1, early_returns.items.len);
}

test "alloc creates pointer to typed pointee" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 0, .{ .dbg_stmt = .{ .line = 0, .column = 0 } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    // dbg_stmt sets instruction to void (no analysis tracking)
    try std.testing.expect(results[0].refinement != null);
    try std.testing.expectEqual(.void, std.meta.activeTag(results[0].get(&refinements).*));
    // alloc creates pointer; pointee type is determined by .ty parameter
    try std.testing.expect(results[1].refinement != null);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(results[1].get(&refinements).*));
    const pointee_idx = results[1].get(&refinements).pointer.info.to;
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(pointee_idx).*));
    // uninitialized instruction has no refinement yet
    try std.testing.expectEqual(null, results[2].refinement);
}

test "load from undefined instruction reports use before assign" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 4);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);

    // Set up: alloc creates pointer to future, store with .undefined transforms to scalar+undefined
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } } } });

    // Load from undefined instruction should return error
    try std.testing.expectError(error.UseBeforeAssign, Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } }));
}

test "load from defined instruction does not report error" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 4);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);

    // Set up: alloc then store a real value
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });

    // Load from defined instruction should NOT return error
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
}

test "all instructions get valid refinements after operations" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 5);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);

    // Apply various operations that should all set refinements
    try Inst.apply(state, 0, .{ .dbg_stmt = .{ .line = 0, .column = 0 } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 4, .{ .block = .{ .ty = .{ .void = {} } } });

    // All instructions should have valid refinements
    assertAllValid(&refinements, results);
}

test "ret_safe writes return value to return slot" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    try ctx.push_fn("test_func"); // ret_safe needs a function name on stacktrace

    // Global refinements table - return slot pre-allocated with typed slot
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const return_type: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const return_ref = try tag.typeToRefinement(return_type, &refinements);
    const return_gid = try refinements.appendEntity(return_ref);

    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);

    // Verify return entity is initially a pointer (typed slot)
    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(return_gid).*));

    // Create state with return_gid pointing to return slot
    const state = State{
        .ctx = &ctx,
        .results = results,
        .refinements = &refinements,
        .return_gid = return_gid,
    };

    // Allocate and store a value
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    const ptr_gid = results[0].refinement.?;
    refinements.at(refinements.at(ptr_gid).pointer.info.to).scalar.analyte.memory_safety = .{ .interned = ctx.meta };
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });

    // Return the value from instruction 0
    try Inst.apply(state, 2, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });

    // Verify return entity is still a pointer (overwritten with return value)
    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(return_gid).*));
}

test "ret_safe with void src sets return to void" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    try ctx.push_fn("test_func");

    // Global refinements table - return slot pre-allocated with void type
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const return_gid = try refinements.appendEntity(.{ .void = {} });

    const results = try make_results_list(allocator, 1);
    defer clear_results_list(results, allocator);

    // Create state with return_gid
    const state = State{
        .ctx = &ctx,
        .results = results,
        .refinements = &refinements,
        .return_gid = return_gid,
    };

    // Return void
    try Inst.apply(state, 0, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });

    // Verify return entity is still void
    try std.testing.expectEqual(.void, std.meta.activeTag(refinements.at(return_gid).*));
}

test "ret_safe at entrypoint succeeds" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    try ctx.push_fn("test_func");

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // Create typed return slot (like entrypoint would)
    const return_type: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const return_ref = try tag.typeToRefinement(return_type, &refinements);
    const return_gid = try refinements.appendEntity(return_ref);

    const results = try make_results_list(allocator, 2);
    defer clear_results_list(results, allocator);

    const state = State{
        .ctx = &ctx,
        .results = results,
        .refinements = &refinements,
        .return_gid = return_gid,
    };

    // Allocate a value
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    const ptr_gid = results[0].refinement.?;
    refinements.at(refinements.at(ptr_gid).pointer.info.to).scalar.analyte.memory_safety = .{ .interned = ctx.meta };
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });

    // Return - should just succeed without error
    try Inst.apply(state, 1, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });
}

test "allocator remap builds optional around copied old slice" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 3);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{ .multiplicity = .region } } } });

    const old_slice_gid = results[0].refinement.?;
    const old_region_gid = refinements.at(old_slice_gid).pointer.info.to;

    const return_type: tag.Type = .{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };
    const args = [_]tag.Src{
        .{ .interned = .{ .ip_idx = 0, .ty = .{ .allocator = .{ .type_id = 0 } } } },
        .{ .inst = 0 },
        .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } },
    };
    try Inst.call(state, 1, null, return_type, &args, "std.mem.Allocator.remap");

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.optional, std.meta.activeTag(result_ref.*));

    const payload_gid = result_ref.optional.to;
    try std.testing.expect(payload_gid != old_slice_gid);

    const payload_ref = refinements.at(payload_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(payload_ref.*));
    try std.testing.expectEqual(old_region_gid, payload_ref.pointer.info.to);
}

test "mem.asBytes call rewrite creates valid raw-byte pointer view" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const results = try make_results_list(allocator, 2);
    defer clear_results_list(results, allocator);

    const state = testState(&ctx, results, &refinements);

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    const src_ptr_gid = results[0].refinement.?;
    const src_pointee_gid = refinements.at(src_ptr_gid).pointer.info.to;
    const return_type: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
    const args = [_]tag.Src{.{ .inst = 0 }};

    try Inst.call(state, 1, null, return_type, &args, "mem.asBytes");

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(src_pointee_gid, result_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, result_ref.pointer.info.raw_bytes.?);
    try std.testing.expect(result_ref.pointer.analyte.undefined_safety != null);
    try std.testing.expect(result_ref.pointer.analyte.memory_safety != null);
    refinements.testValid(state.base_gid);
}

fn countedBodyRuns(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    // Different states in each run: run 0 sets element 0
    const run = state.refinements.currentRun(1);
    try std.testing.expect(run < 2);
    try Inst.apply(state, 4, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 2 }, .index = .{ .sweep = 1 } } });
    const array = state.refinements.at(state.results[3].refinement.?).@"struct";
    try std.testing.expectEqual(array.fields[run], state.refinements.at(state.results[4].refinement.?).pointer.info.to);
    try Inst.apply(state, 3, .{ .br = .{ .block = 5, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    runs_seen += 1;
}

fn countedBodyExits(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = null } });
    try std.testing.expectEqual(2, state.refinements.currentRun(1));
    try Inst.apply(state, 3, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    exits_seen += 1;
}

var runs_seen: usize = 0;
var exits_seen: usize = 0;

fn countedLoopBody(state: State) anyerror!void {
    try Inst.apply(state, 5, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.counted_cond_br(state, 6, 1, 5, 2, countedBodyRuns, countedBodyExits);
    try Inst.apply(state, 7, .{ .repeat = .{ .loop_inst = 1 } });
}

fn fillingLoopBody(state: State) anyerror!void {
    try Inst.apply(state, 5, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.cond_br(state, 6, fillingBodyRuns, fillingBodyExits);
    try Inst.apply(state, 7, .{ .repeat = .{ .loop_inst = 1 } });
}

fn fillingBodyRuns(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    try Inst.apply(state, 4, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } } } });
    try Inst.apply(state, 3, .{ .br = .{ .block = 5, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
}

fn fillingBodyExits(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = null } });
    try Inst.apply(state, 8, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
}

test "what a loop sets is only defined after it if it runs at least once" {
    const allocator = std.testing.allocator;
    for ([_]bool{ true, false }) |runs_once| {
        var buf: [1024]u8 = undefined;
        var discarding = std.Io.Writer.Discarding.init(&buf);
        var ctx = Context.init(allocator, &discarding.writer);
        defer ctx.deinit();
        var refinements = Refinements.init(allocator);
        defer refinements.deinit();
        const results = try make_results_list(allocator, 9);
        defer clear_results_list(results, allocator);
        const state = testState(&ctx, results, &refinements);

        try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
        try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
        try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 2, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } } } });
        if (runs_once) try Inst.filling_loop(state, 1, 8, &.{}, fillingLoopBody) else try Inst.loop(state, 1, fillingLoopBody);

        const loaded = Inst.apply(state, 4, .{ .load = .{ .ptr = .{ .inst = 2 } } });
        if (runs_once) try loaded else try std.testing.expectError(error.InconsistentBranches, loaded);
    }
}

test "a loop only counts as filling an argument that is a whole variable" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const state = testState(&ctx, &.{}, &refinements);

    // `main` has no arguments, so only what it passes itself is whole
    Inst.passWhole(state, &.{ .{ .arg = 1 }, .{ .arg = 2, .if_whole = &.{0} } });
    try std.testing.expect(!ctx.passed_whole.isSet(0));
    try std.testing.expect(ctx.passed_whole.isSet(1));
    try std.testing.expect(!ctx.passed_whole.isSet(2));

    ctx.whole_args = ctx.passed_whole;
    try std.testing.expect(areWhole(state, &.{1}));
    try std.testing.expect(!areWhole(state, &.{ 1, 2 }));
}

fn checkBaseInLoop(state: State) anyerror!void {
    try std.testing.expectEqual(1, state.base_gid);
    try Inst.apply(state, 3, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
}

fn checkBaseInCase(state: State) anyerror!void {
    try std.testing.expectEqual(1, state.base_gid);
}

test "loops and switches know which entities belong to the caller" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    _ = try refinements.appendEntity(.{ .void = {} });
    const results = try make_results_list(allocator, 4);
    defer clear_results_list(results, allocator);
    var state = testState(&ctx, results, &refinements);
    state.base_gid = 1;

    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.loop(state, 1, checkBaseInLoop);
    try Inst.switch_br(state, 2, .{ checkBaseInCase, checkBaseInCase });
}

fn endsWithTrue(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    try Inst.apply(state, 4, .{ .br = .{ .block = 1, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} }, .value = 1 } } } });
}

fn setsAndEnds(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = null } });
    try Inst.apply(state, 5, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } } } });
    // The value isn't known, so it can be true as well
    try Inst.apply(state, 6, .{ .br = .{ .block = 1, .src = .{ .interned = .{ .ip_idx = 2, .ty = .{ .scalar = .{} } } } } });
}

test "the result of a block tells whether a path that sets a value ran" {
    const allocator = std.testing.allocator;
    for ([_]bool{ true, false }) |result| {
        var buf: [1024]u8 = undefined;
        var discarding = std.Io.Writer.Discarding.init(&buf);
        var ctx = Context.init(allocator, &discarding.writer);
        defer ctx.deinit();
        var refinements = Refinements.init(allocator);
        defer refinements.deinit();
        const results = try make_results_list(allocator, 9);
        defer clear_results_list(results, allocator);
        const state = testState(&ctx, results, &refinements);

        try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
        try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 3, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } } } });
        try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .scalar = .{} } } });
        try Inst.cond_br(state, 7, endsWithTrue, setsAndEnds);

        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = result, .condition_idx = null, .checked_result = .{ .inst = 1, .returned = result } } });
        const loaded = Inst.apply(state, 8, .{ .load = .{ .ptr = .{ .inst = 2 } } });
        if (result) try std.testing.expectError(error.InconsistentBranches, loaded) else try loaded;
    }
}

fn jumpsEarly(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    // An entity of its own, which gets the same number as one that the other path makes
    try Inst.apply(state, 4, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 5, .{ .br = .{ .block = 1, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
}

fn goesOn(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = null } });
}

test "a path that jumps to the end of a block keeps its own state" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 9);
    defer clear_results_list(results, allocator);
    const state = testState(&ctx, results, &refinements);

    try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 2, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } } } });
    try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.open_block(state, 1);
    try Inst.cond_br(state, 6, jumpsEarly, goesOn);
    // Only runs on the path that didn't jump
    try Inst.apply(state, 4, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 7, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } } } });
    try Inst.apply(state, 8, .{ .br = .{ .block = 1, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    try std.testing.expect(try Inst.close_block(state, 1));

    try std.testing.expectEqual(0, ctx.block_stack.items.len);
    try std.testing.expectError(error.InconsistentBranches, Inst.apply(state, 4, .{ .load = .{ .ptr = .{ .inst = 2 } } }));
}

test "the code after a block isn't reached if no path ends the block" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 2);
    defer clear_results_list(results, allocator);
    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.open_block(state, 1);
    try std.testing.expect(!try Inst.close_block(state, 1));
}

test "a counted loop uses one element per run and exits after the last" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 8);
    defer clear_results_list(results, allocator);

    const first = try refinements.appendEntity(.{ .scalar = .{} });
    const second = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try allocator.dupe(Gid, &.{ first, second });
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .multiplicity = .region, .type_id = 0 } });
    results[3].refinement = array_gid;
    results[2].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid } } });
    tag.splatInit(&refinements, array_gid, &ctx, .defined);
    tag.splatInit(&refinements, results[2].refinement.?, &ctx, .defined);

    const state = testState(&ctx, results, &refinements);
    runs_seen = 0;
    exits_seen = 0;
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.counted_loop(state, 1, 2, &.{2}, countedLoopBody);
    try std.testing.expectEqual(2, runs_seen);
    try std.testing.expectEqual(1, exits_seen);
    try std.testing.expectEqual(0, refinements.counted_runs.items.len);
}

fn sliceLoopBody(state: State) anyerror!void {
    try Inst.apply(state, 5, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.slice_cond_br(state, 6, 1, 5, 2, sliceBodyRuns, sliceBodyExits);
    try Inst.apply(state, 7, .{ .repeat = .{ .loop_inst = 1 } });
}

fn sliceBodyRuns(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    try Inst.apply(state, 3, .{ .br = .{ .block = 5, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    runs_seen += 1;
    if (state.refinements.isCounted(1)) counted_seen += 1;
}

fn sliceBodyExits(state: State) anyerror!void {
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = null } });
    try Inst.apply(state, 3, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    exits_seen += 1;
}

var counted_seen: usize = 0;

test "a loop over a slice is counted if the length is known" {
    const allocator = std.testing.allocator;
    for ([_]?usize{ 0, 1, 3, 17, null }) |len| {
        var buf: [1024]u8 = undefined;
        var discarding = std.Io.Writer.Discarding.init(&buf);
        var ctx = Context.init(allocator, &discarding.writer);
        defer ctx.deinit();
        var refinements = Refinements.init(allocator);
        defer refinements.deinit();
        const results = try make_results_list(allocator, 8);
        defer clear_results_list(results, allocator);
        const element = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
        results[2].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = element, .len = len } } });
        tag.splatInit(&refinements, element, &ctx, .defined);
        tag.splatInit(&refinements, results[2].refinement.?, &ctx, .defined);

        const state = testState(&ctx, results, &refinements);
        runs_seen = 0;
        exits_seen = 0;
        counted_seen = 0;
        try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
        try Inst.slice_loop(state, 1, 2, &.{2}, &.{}, sliceLoopBody);
        const is_counted = len != null and len.? <= 16;
        try std.testing.expectEqual(if (is_counted) len.? else 0, counted_seen);
        if (is_counted) try std.testing.expectEqual(1, exits_seen) else try std.testing.expect(runs_seen > 0);
        try std.testing.expectEqual(0, refinements.counted_runs.items.len);
    }
}

test "a loop over a slice isn't counted if the elements share an entity" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 8);
    defer clear_results_list(results, allocator);
    const element = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try allocator.dupe(Gid, &.{ element, element });
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .multiplicity = .region, .type_id = 0 } });
    results[2].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid, .len = 1 } } });
    tag.splatInit(&refinements, array_gid, &ctx, .defined);
    tag.splatInit(&refinements, results[2].refinement.?, &ctx, .defined);

    runs_seen = 0;
    counted_seen = 0;
    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.slice_loop(state, 1, 2, &.{2}, &.{}, sliceLoopBody);
    try std.testing.expect(runs_seen > 0);
    try std.testing.expectEqual(0, counted_seen);
}

test "a loop with a constant length isn't counted if the elements share an entity" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 8);
    defer clear_results_list(results, allocator);
    const element = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try allocator.dupe(Gid, &.{ element, element });
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .multiplicity = .region, .type_id = 0 } });
    results[2].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid } } });
    tag.splatInit(&refinements, array_gid, &ctx, .defined);
    tag.splatInit(&refinements, results[2].refinement.?, &ctx, .defined);

    runs_seen = 0;
    counted_seen = 0;
    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });
    // The base at 4 is only made in the loop
    try Inst.counted_loop(state, 1, 1, &.{ 4, 2 }, constantLoopBody);
    try std.testing.expect(runs_seen > 0);
    try std.testing.expectEqual(0, counted_seen);
}

test "a loop over a sampled array has a third run for the rest" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 8);
    defer clear_results_list(results, allocator);
    // 2 and 3 are whole slices, 4 is a part of one
    for ([_]usize{ 2, 3, 4 }, [_]?usize{ 3, 3, null }) |inst, len| {
        const fields = try allocator.alloc(Gid, Refinements.sample_len);
        for (fields) |*field| field.* = try refinements.appendEntity(.{ .scalar = .{} });
        const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .is_sample = true, .multiplicity = .region, .type_id = 0 } });
        results[inst].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid, .len = len } } });
        tag.splatInit(&refinements, array_gid, &ctx, .defined);
        tag.splatInit(&refinements, results[inst].refinement.?, &ctx, .defined);
    }
    const state = testState(&ctx, results, &refinements);
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .void = {} } } });

    counted_seen = 0;
    rest_seen = 0;
    try Inst.slice_loop(state, 1, 2, &.{ 2, 3 }, &.{}, sampleLoopBody);
    try std.testing.expectEqual(3, counted_seen);
    try std.testing.expectEqual(1, rest_seen);

    // The rest of the slice isn't the rest of the other one
    counted_seen = 0;
    try Inst.slice_loop(state, 1, 2, &.{2}, &.{3}, sampleLoopBody);
    try Inst.slice_loop(state, 1, 2, &.{ 2, 4 }, &.{}, sampleLoopBody);
    // 5 is only made in the loop
    try Inst.slice_loop(state, 1, 2, &.{2}, &.{5}, sampleLoopBody);
    try std.testing.expectEqual(0, counted_seen);

    // The same for a loop over arrays whose length is part of the type
    try Inst.sampled_loop(state, 1, &.{2}, &.{3}, sampledLoopBody);
    try std.testing.expectEqual(0, counted_seen);
    rest_seen = 0;
    try Inst.sampled_loop(state, 1, &.{ 2, 3 }, &.{}, sampledLoopBody);
    try std.testing.expectEqual(3, counted_seen);
    try std.testing.expectEqual(1, rest_seen);
}

fn sampledLoopBody(state: State) anyerror!void {
    if (state.refinements.isCounted(1) and state.refinements.currentRun(1) == Refinements.rest_run) rest_seen += 1;
    try Inst.apply(state, 5, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.counted_cond_br(state, 6, 1, 5, Refinements.sample_len, sliceBodyRuns, sliceBodyExits);
    try Inst.apply(state, 7, .{ .repeat = .{ .loop_inst = 1 } });
}

var rest_seen: usize = 0;

fn sampleLoopBody(state: State) anyerror!void {
    if (state.refinements.isCounted(1) and state.refinements.currentRun(1) == Refinements.rest_run) rest_seen += 1;
    try sliceLoopBody(state);
}

test "a slice of three elements isn't a whole sampled array" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try make_results_list(allocator, 2);
    defer clear_results_list(results, allocator);
    const fields = try allocator.alloc(Gid, Refinements.sample_len);
    for (fields) |*field| field.* = try refinements.appendEntity(.{ .scalar = .{} });
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .is_sample = true, .multiplicity = .region, .type_id = 0 } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid } } });
    results[1].refinement = array_gid;
    const state = testState(&ctx, results, &refinements);

    Inst.setSliceLength(state, 0, 2);
    try std.testing.expectEqual(2, refinements.at(results[0].refinement.?).pointer.info.len);
    Inst.setSliceLength(state, 0, 3);
    try std.testing.expectEqual(null, refinements.at(results[0].refinement.?).pointer.info.len);

    // Loaded as an array of five, the elements can't be told apart
    tag.splatInit(&refinements, array_gid, &ctx, .defined);
    try Inst.setLoadedLength(state, 1, 5);
    const array = refinements.at(array_gid).@"struct";
    try std.testing.expectEqual(5, array.fields.len);
    try std.testing.expect(!array.is_sample and !array.hasSeparateElements());
}

fn constantLoopBody(state: State) anyerror!void {
    try Inst.apply(state, 5, .{ .block = .{ .ty = .{ .void = {} } } });
    try Inst.counted_cond_br(state, 6, 1, 5, 1, sliceBodyRuns, sliceBodyExits);
    try Inst.apply(state, 7, .{ .repeat = .{ .loop_inst = 1 } });
}

test "an early return shares what existed before the outermost branch" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const early_return: State = .{ .ctx = &ctx, .results = &.{}, .refinements = &refinements, .return_gid = 0, .shared_len = 9 };
    var inner: std.ArrayListUnmanaged(State) = .empty;
    defer inner.deinit(allocator);
    try addEarlyReturns(&inner, allocator, &.{early_return}, 7);
    var outer: std.ArrayListUnmanaged(State) = .empty;
    defer outer.deinit(allocator);
    try addEarlyReturns(&outer, allocator, inner.items, 5);
    try addEarlyReturns(&outer, allocator, &.{early_return}, 12); // the table was shorter when it returned

    try std.testing.expectEqual(5, outer.items[0].shared_len);
    try std.testing.expectEqual(9, outer.items[1].shared_len);
}
