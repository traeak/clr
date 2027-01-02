const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Gid = Refinements.Gid;
const core = @import("../core.zig");
const Meta = core.Meta;
const tag = @import("../tag.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const gates = @import("gates.zig");

/// NullSafety tracks null-checking state for optionals.
pub const NullSafety = union(enum) {
    // the result of null and non_null merged, or
    // the result of a newly created nullable that hasn't been initialized.
    unknown: void,
    // was checked, or is taken to hold a value. It can't be used to skip a branch.
    non_null: Meta,
    // was made from a value that can't be null. The branch for null can't run.
    proven_non_null: Meta,
    null: Meta,

    pub fn initModule(allocator: std.mem.Allocator) !void {
        _ = allocator;
    }

    pub fn deinitModule() void {}

    /// Trivial copy - no heap allocations to duplicate.
    pub fn copy(self: @This(), allocator: std.mem.Allocator) error{OutOfMemory}!@This() {
        _ = allocator;
        return self;
    }

    /// Hash this analysis state for memoization.
    pub fn hash(self: @This(), hasher: *std.hash.Wyhash) void {
        hasher.update(&.{@intFromEnum(self)});
    }

    /// Initialize null_safety on optionals.
    /// For all InitState values, optionals start as `.unknown` - we don't know
    /// whether they're null or non-null until runtime checks establish it.
    pub fn init(refinements: *Refinements, gid: Gid, ctx: ?*Context, state: tag.InitState) void {
        _ = ctx;
        _ = state;
        initOptionalsUnknown(refinements, gid);
    }

    /// is_non_null is a pure operation - it tests nullity and returns a boolean.
    /// It does NOT modify the optional's analyte. The narrowing happens in cond_br.
    pub fn is_non_null(state: State, index: usize, params: tag.IsNonNull) !void {
        _ = state;
        _ = index;
        _ = params;
        // Pure operation - does nothing to the analyte
    }

    /// is_null is a pure operation - it tests nullity and returns a boolean.
    /// It does NOT modify the optional's analyte. The narrowing happens in cond_br.
    pub fn is_null(state: State, index: usize, params: tag.IsNull) !void {
        _ = state;
        _ = index;
        _ = params;
        // Pure operation - does nothing to the analyte
    }

    /// A block result yielded from a constant is as null or non-null as the constant.
    /// Instruction sources already carry their state through the value copy.
    pub fn br(state: State, index: usize, params: tag.Br) !void {
        _ = index;
        if (state.ctx.exported != null) noteCombinedCheck(state, params);
        if (params.src != .interned) return;
        const interned = params.src.interned;
        // Tracked globals are value-copied by the tag handler, state included
        if (state.refinements.getGlobal(interned.ip_idx) != null) return;
        applyInternedNullSafety(state.refinements, state.results[params.block].refinement.?, interned.ty, state.ctx.meta);
    }

    /// wrap_optional constructs an optional from a value that can't be null.
    pub fn wrap_optional(state: State, index: usize, params: tag.WrapOptional) !void {
        _ = params;
        const result_gid = state.results[index].refinement orelse
            std.debug.panic("null_safety.wrap_optional: result instruction {d} has no refinement", .{index});
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .optional) return;
        result_ref.optional.analyte.null_safety = .{ .proven_non_null = state.ctx.meta };
    }

    /// The optional gets a value. If the pointer can point to several, it isn't known which one does.
    pub fn optional_payload_ptr_set(state: State, index: usize, params: tag.OptionalPayloadPtrSet) !void {
        _ = index;
        const ptr_gid = try Inst.srcToGid(state, params.src);
        switch (state.refinements.at(ptr_gid).*) {
            .pointer => |p| state.refinements.at(p.info.to).optional.analyte.null_safety = .{ .proven_non_null = state.ctx.meta },
            .pointer_union => |p| for (p.members) |member| {
                state.refinements.at(member.to).optional.analyte.null_safety = .unknown;
            },
            else => unreachable, // the tag handler panics for others
        }
    }

    /// bitcast from a pointer to an optional-pointer is taken to hold a value. It isn't proven:
    /// codegen uses wrap_optional for pointers that can't be null, and bitcast for e.g. C pointers.
    pub fn bitcast(state: State, index: usize, params: tag.Bitcast) !void {
        if (params.ty != .optional or params.ty.optional.to.* != .pointer) return;

        const result_gid = state.results[index].refinement orelse
            std.debug.panic("null_safety.bitcast: result instruction {d} has no refinement", .{index});
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .optional) return;

        const src_gid: ?Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("null_safety.bitcast: source instruction {d} has no refinement", .{inst}),
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        const src = src_gid orelse return;
        if (state.refinements.at(src).* != .pointer) return;

        result_ref.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
    }

    const CheckedOptional = struct { inst: usize, is_non_null_check: bool };

    /// The instruction holding the optional that a branch condition checks for null.
    /// Null if the condition isn't a null check of a tracked optional.
    fn checkedOptional(state: State, params: tag.CondBr) ?CheckedOptional {
        const condition_idx = params.condition_idx orelse return null; // comptime condition
        const cond_tag = state.results[condition_idx].inst_tag orelse return null; // result of a call

        // Get source optional and whether this is is_non_null (vs is_null)
        const src: tag.Src, const is_non_null_check: bool = switch (cond_tag) {
            .is_non_null => |t| .{ t.src, true },
            .is_null => |t| .{ t.src, false },
            else => return null, // Not a null check
        };
        const opt_inst = switch (src) {
            .inst => |i| i,
            else => return null, // Comptime - no tracking needed
        };
        const opt_gid = state.results[opt_inst].refinement orelse
            std.debug.panic("null_safety: checked optional instruction {d} has no refinement", .{opt_inst});
        if (state.refinements.at(opt_gid).* != .optional) return null; // not tracked as an optional
        return .{ .inst = opt_inst, .is_non_null_check = is_non_null_check };
    }

    /// Called by Inst.cond_br when cond_br returned error.BranchCannotRun and the other
    /// branch doesn't continue either, so nothing after the check runs.
    /// If the other branch reaches `unreachable` or a panic, that is an unwrap of null.
    /// Otherwise it just goes elsewhere, e.g. `orelse return`. The code after it is still analyzed
    /// and needs a value, so forget the null. The branch then continues with a value.
    pub fn branch_cannot_run(state: State, params: tag.CondBr, other_branch_fails: bool) !void {
        const checked = checkedOptional(state, params) orelse return; // it is about something else
        const inst = state.results[checked.inst];
        const analyte = &state.refinements.at(inst.refinement.?).optional.analyte;
        if (analyte.null_safety.? == .proven_non_null) {
            // The code after the check is still analyzed, but only as if the value was checked
            analyte.null_safety = analyte.null_safety.?.withoutProof();
            return;
        }
        if (other_branch_fails) return analyte.null_safety.?.reportNullUnwrap(state.ctx, inst.name_id);
        analyte.null_safety = .{ .unknown = {} };
    }

    /// cond_br is emitted at branch start - look up the source optional directly
    /// from the condition instruction's tag and update null_safety based on the branch.
    ///
    /// Returns error.BranchCannotRun, before changing anything, if the branch needs
    /// the value of an optional that is known to be null, or is for null and the optional
    /// is proven to hold a value. Inst.cond_br handles it.
    pub fn cond_br(state: State, index: usize, params: tag.CondBr) !void {
        const refinements = state.refinements;
        const ctx = state.ctx;

        const checked = checkedOptional(state, params) orelse return; // not a null check
        const opt_inst = checked.inst;
        const opt_ref = refinements.at(state.results[opt_inst].refinement.?);

        // Determine if this is the non-null branch
        // is_non_null + true branch = non_null, is_non_null + false branch = null
        // is_null + true branch = null, is_null + false branch = non_null
        const is_non_null_branch = checked.is_non_null_check == params.branch;

        // Only narrow if state is unchecked (null) or .unknown - don't overwrite known state
        const ns = opt_ref.optional.analyte.null_safety;
        // In an exported function, the safety check of `.?` doesn't make up for a missing check
        if (index != 0 and ns != null and ns.? == .unknown and valueIsFromC(state, opt_inst)) return;
        if (index == 0 and ns != null and ns.?.isKnown()) ctx.known_branches += 1;
        if (ns != null and ns.? != .unknown) {
            // Branch functions apply cond_br at index 0. The safety check of `.?` applies it at
            // its own index, and has no branch to skip: optional_payload reports the known null.
            const excluded: std.meta.Tag(NullSafety) = if (is_non_null_branch) .null else .proven_non_null;
            if (index == 0 and ns.? == excluded) return error.BranchCannotRun;
            // The value was only assumed to be there. Warnings about null go on with that.
            if (index == 0 and !is_non_null_branch) opt_ref.optional.checked_null = true;
            try narrowStructFieldValOrigin(state, opt_inst, ns.?);
            return;
        }

        if (is_non_null_branch) {
            opt_ref.optional.analyte.null_safety = .{ .non_null = ctx.meta };
            if (ctx.exported != null) markOriginsChecked(state, opt_inst);
        } else {
            opt_ref.optional.analyte.null_safety = .{ .null = ctx.meta };
        }
        try narrowStructFieldValOrigin(state, opt_inst, opt_ref.optional.analyte.null_safety.?);
    }

    /// The variable that the checked value was loaded from, and those that it was stored in, hold a value too. Only done for exported functions: C code often checks an argument once with `if (arg == null) return`
    /// and then uses `arg.?`. In other programs, only the idiomatic forms count (see LIMITATIONS.md).
    fn markOriginsChecked(state: State, checked_inst: usize) void {
        for (state.results, 0..) |result, inst| {
            const inst_tag = result.inst_tag orelse continue; // hasn't run
            switch (inst_tag) {
                .load => |params| if (inst == checked_inst) markVariableChecked(state, params.ptr, checked_inst),
                .store => |params| if (params.src == .inst and params.src.inst == checked_inst) markVariableChecked(state, params.ptr, checked_inst),
                else => {}, // doesn't connect a variable with the value
            }
        }
    }

    /// `a == null or b == null` ends with a boolean that doesn't tell which optional it is about. Remember the
    /// optionals, so that nothing is reported about them if it isn't known later whether they are null.
    fn noteCombinedCheck(state: State, params: tag.Br) void {
        if (state.refinements.at(state.results[params.block].refinement.?).* != .scalar) return; // not a condition
        switch (params.src) {
            .inst => |inst| noteChecked(state, state.results[inst].inst_tag orelse return), // the result of a call
            .interned => {
                // The branch that the first check led to, which gives `true` for `or` and `false` for `and`
                const inst_tag = state.results[0].inst_tag orelse return; // the first instruction doesn't run
                if (inst_tag != .cond_br) return; // not in a branch
                const condition = inst_tag.cond_br.condition_idx orelse return; // comptime condition
                noteChecked(state, state.results[condition].inst_tag orelse return); // the result of a call
            },
            .fnptr => {}, // not a condition
        }
    }

    fn noteChecked(state: State, check: tag.AnyTag) void {
        const src = switch (check) {
            inline .is_null, .is_non_null => |params| params.src,
            else => return, // another condition
        };
        if (src != .inst) return; // constant
        const checks = &state.ctx.combined_null_checks;
        checks.put(state.ctx.allocator, state.results[src.inst].refinement.?, {}) catch @panic("out of memory");
        for (state.results, 0..) |result, inst| {
            const inst_tag = result.inst_tag orelse continue; // hasn't run
            const ptr = switch (inst_tag) {
                .load => |params| if (inst == src.inst) params.ptr else continue,
                .store => |params| if (params.src == .inst and params.src.inst == src.inst) params.ptr else continue,
                else => continue, // doesn't connect a variable with the value
            };
            const variable = variableOf(state, ptr) orelse continue; // constant, or one of several variables
            checks.put(state.ctx.allocator, variable, {}) catch @panic("out of memory");
        }
    }

    /// Whether a combined condition checked this value, or the variable that it was loaded from.
    fn hasCombinedCheck(state: State, inst: usize) bool {
        const checks = state.ctx.combined_null_checks;
        if (checks.count() == 0) return false;
        if (checks.contains(state.results[inst].refinement.?)) return true;
        const inst_tag = state.results[inst].inst_tag orelse return false; // the result of a call
        if (inst_tag != .load) return false; // isn't the value of a variable
        return checks.contains(variableOf(state, inst_tag.load.ptr) orelse return false); // constant, or one of several
    }

    fn markVariableChecked(state: State, ptr: tag.Src, checked_inst: usize) void {
        const refinements = state.refinements;
        const variable_gid = variableOf(state, ptr) orelse return; // constant, or one of several variables
        const variable = &refinements.at(variable_gid).optional;
        if (variable.analyte.null_safety.? != .unknown) return;
        // The variable can have another value since
        const checked_payload = refinements.at(refinements.at(state.results[checked_inst].refinement.?).optional.to);
        const payload = refinements.at(variable.to);
        if (payload.* == .pointer and checked_payload.* == .pointer and payload.pointer.info.to != checked_payload.pointer.info.to) return;
        variable.analyte.null_safety = .{ .non_null = state.ctx.meta };
    }

    /// The optional that a pointer leads to. Null if it isn't tracked, or can be one of several.
    fn variableOf(state: State, ptr: tag.Src) ?Gid {
        const ptr_gid = switch (ptr) {
            .inst => |inst| state.results[inst].refinement.?,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return null, // constant
            .fnptr => return null, // not a variable
        };
        if (state.refinements.at(ptr_gid).* != .pointer) return null; // one of several
        const gid = state.refinements.at(ptr_gid).pointer.info.to;
        return if (state.refinements.at(gid).* == .optional) gid else null;
    }

    /// `x.?.field` and `if (x) |*value|` take a pointer to the value of an optional. In an exported function, that
    /// has to be checked first if it came from C code, like the value itself.
    pub fn optional_payload_ptr(state: State, index: usize, params: tag.OptionalPayloadPtr) !void {
        _ = index;
        if (state.ctx.exported == null) return;
        const gid = variableOf(state, params.src) orelse return; // constant, or one of several variables
        const in_global = isInGlobal(state, params.src, gid);
        if (!in_global and !variableIsFromC(state, gid) or isInCheckedBranch(state, params.src)) return;
        const name_id = switch (params.src) {
            .inst => |inst| state.results[inst].name_id,
            .interned, .fnptr => null,
        };
        const ns = state.refinements.at(gid).optional.analyte.null_safety.?;
        switch (ns) {
            .unknown => if (!in_global and !state.ctx.combined_null_checks.contains(gid)) return reportUncheckedUnwrap(state.ctx, name_id),
            .null => return ns.reportNullUnwrap(state.ctx, name_id),
            .non_null, .proven_non_null => {},
        }
    }

    /// Whether C code made this optional, so that `.?` needs a check first. Zig code often knows when one that it made
    /// itself holds a value. The same goes for globals, which another function usually has to set first.
    fn valueIsFromC(state: State, inst: usize) bool {
        if (state.ctx.exported == null) return false;
        const refinements = state.refinements;
        const optional = refinements.at(state.results[inst].refinement.?).optional;
        if (isLoadedFromGlobal(state, inst)) return false;
        const payload_is_from_c = pointsToC(refinements, optional.to);
        const inst_tag = state.results[inst].inst_tag orelse return payload_is_from_c; // the result of a call
        if (inst_tag != .load) return payload_is_from_c; // not in memory
        const gid = variableOf(state, inst_tag.load.ptr) orelse return payload_is_from_c; // constant, or one of several variables
        return payload_is_from_c or variableIsFromC(state, gid);
    }

    /// Whether an exported function took this value from a global. `.?` is accepted then.
    fn isLoadedFromGlobal(state: State, inst: usize) bool {
        if (state.ctx.exported == null) return false;
        const inst_tag = state.results[inst].inst_tag orelse return false; // the result of a call
        if (inst_tag != .load) return false; // not in memory
        const gid = variableOf(state, inst_tag.load.ptr) orelse return false; // constant, or one of several variables
        return isInGlobal(state, inst_tag.load.ptr, gid);
    }

    /// Another function gets a value, and can't tell that it comes from a global. Take it to be set from here on. It
    /// isn't proven, so that function can still check it.
    fn passGlobalOn(state: State, src: tag.Src) void {
        if (src != .inst or !isLoadedFromGlobal(state, src.inst)) return; // constant, or from elsewhere
        const ref = state.refinements.at(state.results[src.inst].refinement.?);
        if (ref.* != .optional or ref.optional.analyte.null_safety.? != .unknown) return; // nothing to assume
        ref.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
    }

    pub fn ret_safe(state: State, index: usize, params: tag.RetSafe) !void {
        _ = index;
        passGlobalOn(state, params.src);
    }

    /// Whether a variable is a global, or a field or an element of one. What a pointer in a global leads to isn't.
    fn isInGlobal(state: State, ptr: tag.Src, gid: Gid) bool {
        return ptr == .interned or tag.splatIsStatic(state.refinements, gid);
    }

    fn variableIsFromC(state: State, gid: Gid) bool {
        const refinements = state.refinements;
        return tag.splatIsFromCaller(refinements, gid) or pointsToC(refinements, refinements.at(gid).optional.to);
    }

    fn pointsToC(refinements: *Refinements, gid: Gid) bool {
        const payload = refinements.at(gid);
        return payload.* == .pointer and tag.splatIsFromCaller(refinements, payload.pointer.info.to);
    }

    /// Whether the running branch belongs to a check of this optional. A `.?` also checks it, but takes the value
    /// after that branch.
    fn isInCheckedBranch(state: State, src: tag.Src) bool {
        const inst_tag = state.results[0].inst_tag orelse return false; // the first instruction doesn't run
        if (inst_tag != .cond_br) return false; // not in a branch
        const condition = inst_tag.cond_br.condition_idx orelse return false; // comptime condition
        const condition_tag = state.results[condition].inst_tag orelse return false; // result of a call
        return switch (condition_tag) {
            .is_non_null_ptr => |check| inst_tag.cond_br.branch and std.meta.eql(check.src, src),
            .is_null_ptr => |check| !inst_tag.cond_br.branch and std.meta.eql(check.src, src),
            else => false,
        };
    }

    fn narrowStructFieldValOrigin(state: State, value_inst: usize, null_safety: NullSafety) !void {
        const inst_tag = state.results[value_inst].inst_tag orelse return;
        const field_val = switch (inst_tag) {
            .struct_field_val => |payload| payload,
            else => return,
        };
        const operand = field_val.operand orelse return;
        const container_gid = state.results[operand].refinement orelse
            std.debug.panic("struct_field_val origin instruction {d} has no refinement", .{operand});
        const container_ref = state.refinements.at(container_gid);
        const field_gid = switch (container_ref.*) {
            .@"struct" => |s| s.fields[field_val.field_index],
            .@"union" => |u| u.fields[field_val.field_index] orelse
                std.debug.panic("null_safety.narrowStructFieldValOrigin: union field {d} has no active field entity", .{field_val.field_index}),
            else => |t| std.debug.panic("struct_field_val origin expected struct or union, got {s}", .{@tagName(t)}),
        };
        const field_ref = state.refinements.at(field_gid);
        if (field_ref.* != .optional) return;
        field_ref.optional.analyte.null_safety = null_safety;
        try narrowPriorStructStoreCopies(state, operand, field_val.field_index, null_safety);
    }

    fn narrowPriorStructStoreCopies(state: State, operand_inst: usize, field_index: usize, null_safety: NullSafety) !void {
        for (state.results) |result| {
            const inst_tag = result.inst_tag orelse continue;
            const store_params = switch (inst_tag) {
                .store => |payload| payload,
                else => continue,
            };
            const src_inst = switch (store_params.src) {
                .inst => |src| src,
                else => continue,
            };
            if (src_inst != operand_inst) continue;

            const ptr_gid = switch (store_params.ptr) {
                .inst => |ptr| state.results[ptr].refinement orelse continue,
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse continue,
                .fnptr => continue,
            };
            const ptr_ref = state.refinements.at(ptr_gid);
            if (ptr_ref.* != .pointer) continue;

            const dest_ref = state.refinements.at(ptr_ref.pointer.info.to);
            if (dest_ref.* != .@"struct") continue;
            if (field_index >= dest_ref.@"struct".fields.len) {
                std.debug.panic("struct store copy field index {d} out of bounds", .{field_index});
            }

            const dest_field_gid = dest_ref.@"struct".fields[field_index];
            const dest_field_ref = state.refinements.at(dest_field_gid);
            if (dest_field_ref.* != .optional) continue;
            dest_field_ref.optional.analyte.null_safety = null_safety;
        }
    }

    pub fn hashmap_header(state: State, index: usize, params: tag.HashMapHeader) !void {
        _ = index;
        const metadata_gid = getHashMapMetadataGid(state, params.self);
        const metadata_ref = state.refinements.at(metadata_gid);
        if (metadata_ref.* != .optional) {
            std.debug.panic("hashmap_header: expected metadata optional, got {s}", .{@tagName(metadata_ref.*)});
        }
        metadata_ref.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
    }

    fn getHashMapMetadataGid(state: State, src: tag.Src) Gid {
        const self_gid = switch (src) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("hashmap_header: self instruction {d} has no refinement", .{inst}),
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse
                std.debug.panic("hashmap_header: self interned {d} has no global refinement", .{interned.ip_idx}),
            .fnptr => @panic("hashmap_header: self cannot be a function pointer"),
        };
        const self_ref = state.refinements.at(self_gid);
        const struct_gid = switch (self_ref.*) {
            .pointer => |p| p.info.to,
            .@"struct" => self_gid,
            else => |t| std.debug.panic("hashmap_header: expected self struct or pointer to struct, got {s}", .{@tagName(t)}),
        };
        const struct_ref = state.refinements.at(struct_gid);
        if (struct_ref.* != .@"struct") {
            std.debug.panic("hashmap_header: expected self pointee struct, got {s}", .{@tagName(struct_ref.*)});
        }
        if (struct_ref.@"struct".fields.len == 0) {
            @panic("hashmap_header: self struct has no metadata field");
        }
        return struct_ref.@"struct".fields[0];
    }

    fn markHashMapManagedStorageNonNull(state: State, src: tag.Src) void {
        const self_gid = switch (src) {
            .inst => |inst| state.results[inst].refinement orelse return,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return,
        };
        const self_ref = state.refinements.at(self_gid);
        const managed_gid = if (self_ref.* == .pointer) self_ref.pointer.info.to else self_gid;
        const managed = state.refinements.at(managed_gid);
        if (managed.* != .@"struct" or managed.@"struct".fields.len == 0) return;

        const unmanaged = state.refinements.at(managed.@"struct".fields[0]);
        if (unmanaged.* != .@"struct" or unmanaged.@"struct".fields.len == 0) return;
        const metadata = state.refinements.at(unmanaged.@"struct".fields[0]);
        if (metadata.* != .optional) return;
        metadata.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
    }

    /// remap_setup handler - narrows null_safety for remap result.
    /// Called by Inst.remap_br via splatRemapSetup BEFORE executing each branch.
    /// - Success branch (is_success=true): remap result is .non_null
    /// - Failure branch (is_success=false): remap result is .null
    pub fn remap_setup(
        refinements: *Refinements,
        ctx: *Context,
        is_success: bool,
        old_slice_gid: Gid,
        result_gid: Gid,
    ) void {
        _ = old_slice_gid; // Not needed for null_safety

        const result_ref = refinements.at(result_gid);

        // Should be an optional
        if (result_ref.* != .optional) return;

        // Set null_safety based on which branch we're in
        if (is_success) {
            result_ref.optional.analyte.null_safety = .{ .non_null = ctx.meta };
        } else {
            result_ref.optional.analyte.null_safety = .{ .null = ctx.meta };
        }
    }

    fn reportUncheckedUnwrap(ctx: *Context, name_id: ?u32) anyerror!void {
        if (name_id) |id| {
            const name = ctx.getName(id);
            try ctx.meta.print(ctx.writer, "unchecked optional unwrap of '{s}' in ", .{name});
        } else {
            try ctx.meta.print(ctx.writer, "unchecked optional unwrap in ", .{});
        }
        return error.UncheckedOptionalUnwrap;
    }

    fn reportNullUnwrap(self: @This(), ctx: *Context, name_id: ?u32) anyerror!void {
        if (name_id) |id| {
            const name = ctx.getName(id);
            try ctx.meta.print(ctx.writer, "optional unwrap of known null '{s}' in ", .{name});
        } else {
            try ctx.meta.print(ctx.writer, "optional unwrap of known null in ", .{});
        }
        switch (self) {
            .null => |meta| try meta.print(ctx.writer, "optional set to null in ", .{}),
            else => unreachable,
        }
        return error.NullUnwrap;
    }

    /// optional_payload errors on unchecked unwrap or known null unwrap
    pub fn optional_payload(state: State, index: usize, params: tag.OptionalPayload) !void {
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;
        const src_idx = switch (params.src) {
            .inst => |s| s,
            else => return, // Comptime - always safe
        };

        const optional_idx = results[src_idx].refinement orelse return;
        const ref = refinements.at(optional_idx);
        // optional_payload can apply to optionals or pointers (for error union unwrapping)
        if (ref.* != .optional) return;

        const ns = ref.optional.analyte.null_safety orelse {
            // No null_safety set - check for preceding is_non_null assertion
            // Zig generates is_non_null before optional_payload for .? operator
            if (hasIsNonNullAssertion(results, index, params.src)) return;
            return reportUncheckedUnwrap(ctx, results[src_idx].name_id);
        };
        switch (ns) {
            .unknown => {
                // Unknown state means we tracked this optional and know it might be null
                // (e.g., after branch merge). This is an error regardless of runtime checks.
                if (hasCombinedCheck(state, src_idx) or isLoadedFromGlobal(state, src_idx)) return;
                return reportUncheckedUnwrap(ctx, results[src_idx].name_id);
            },
            .null => return ns.reportNullUnwrap(ctx, results[src_idx].name_id),
            .non_null, .proven_non_null => {}, // Safe
        }
    }

    /// Check if there's a preceding is_non_null assertion on the same source.
    /// Zig generates is_non_null as a runtime safety check before .? (optional_payload).
    ///
    /// This is ONLY used when null_safety is NOT set (we have no tracking for this optional).
    /// In that case, the runtime check prevents undefined behavior, so we allow it.
    ///
    /// This is NOT used when null_safety is .unknown - that means we tracked the optional
    /// and know it might be null (e.g., after branch merge). That's a static analysis error.
    fn hasIsNonNullAssertion(results: []const Inst, index: usize, target_src: tag.Src) bool {
        // Look backward for is_non_null on the same source
        var i: usize = index;
        while (i > 0) {
            i -= 1;
            const inst_tag = results[i].inst_tag orelse continue;
            switch (inst_tag) {
                .is_non_null => |t| {
                    if (std.meta.eql(t.src, target_src)) {
                        return true; // Found matching is_non_null assertion
                    }
                },
                else => {},
            }
        }
        return false;
    }

    /// store tracks assignments to optionals
    pub fn store(state: State, index: usize, params: tag.Store) !void {
        _ = index;
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Get pointer GID based on ptr type (like load does)
        const ptr_idx: Gid = switch (params.ptr) {
            .inst => |ptr| results[ptr].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return, // function pointers - no null tracking
        };
        const ptr_ref = refinements.at(ptr_idx);
        if (ptr_ref.* == .pointer_union) {
            const stores_null = params.src == .interned and params.src.interned.ty == .null;
            for (ptr_ref.pointer_union.members) |member| storeAmbiguous(refinements, member.to, stores_null);
            return;
        }
        if (ptr_ref.* != .pointer) return;

        const pointee_idx = ptr_ref.pointer.info.to;
        const pointee = refinements.at(pointee_idx);

        switch (params.src) {
            .interned => |interned| {
                // A pointer to a tracked global is about to replace the pointer in the slot. What the
                // slot pointed to is separate memory. (For other constants the slot already has a new target.)
                const is_global = refinements.getGlobal(interned.ip_idx) != null;
                if (is_global and (pointee.* == .pointer or pointee.* == .pointer_union)) return;
                applyInternedNullSafety(refinements, pointee_idx, interned.ty, ctx.meta);
            },
            .inst => |src_inst| {
                const src_gid = results[src_inst].refinement orelse return;
                if (pointee.* == .optional) {
                    // What is known about the source stays known, from where it was set
                    const src = refinements.at(src_gid);
                    const src_state = if (src.* == .optional) src.optional.analyte.null_safety else null;
                    pointee.optional.analyte.null_safety = if (src_state != null and src_state.?.isKnown())
                        src_state
                    else if (src_state != null and src_state.? == .unknown and valueIsFromC(state, src_inst))
                        .unknown // C code can pass null
                    else
                        .{ .non_null = ctx.meta };
                } else {
                    copyNullSafetyRecursive(refinements, pointee_idx, src_gid);
                }
            },
            .fnptr => {
                if (pointee.* == .optional) {
                    pointee.optional.analyte.null_safety = .{ .non_null = ctx.meta };
                }
            },
        }
    }

    /// Only one member of a pointer union receives the store, so no member is known to be null
    /// afterwards, and none is known to hold a value after storing null.
    fn storeAmbiguous(refinements: *Refinements, gid: Gid, stores_null: bool) void {
        forgetKnown(refinements, gid);
        const ref = refinements.at(gid);
        if (stores_null and ref.* == .optional) ref.optional.analyte.null_safety = .{ .unknown = {} };
    }

    fn copyNullSafetyRecursive(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const dst = refinements.at(dst_gid);
        const src = refinements.at(src_gid);
        switch (dst.*) {
            .optional => |dst_optional| {
                if (src.* != .optional) return;
                dst.optional.analyte.null_safety = src.optional.analyte.null_safety;
                copyNullSafetyRecursive(refinements, dst_optional.to, src.optional.to);
            },
            // The target is separate memory: the slot is about to point elsewhere,
            // and what it pointed to doesn't change.
            .pointer, .pointer_union => {},
            .errorunion => |dst_errorunion| {
                if (src.* == .errorunion) {
                    copyNullSafetyRecursive(refinements, dst_errorunion.to, src.errorunion.to);
                }
            },
            .@"struct" => |dst_struct| {
                if (src.* != .@"struct") return;
                for (dst_struct.fields, src.@"struct".fields) |dst_field, src_field| {
                    copyNullSafetyRecursive(refinements, dst_field, src_field);
                }
            },
            .@"union" => |dst_union| {
                if (src.* != .@"union") return;
                for (dst_union.fields, src.@"union".fields) |dst_field, src_field| {
                    if (dst_field != null and src_field != null) {
                        copyNullSafetyRecursive(refinements, dst_field.?, src_field.?);
                    }
                }
            },
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    fn applyInternedNullSafety(refinements: *Refinements, dst_gid: Gid, src_ty: tag.Type, meta: Meta) void {
        const dst_ref = refinements.at(dst_gid);
        switch (dst_ref.*) {
            .optional => |o| switch (src_ty) {
                .null => |child_ty| {
                    dst_ref.optional.analyte.null_safety = .{ .null = meta };
                    applyInternedNullSafety(refinements, o.to, child_ty.to.*, meta);
                },
                .optional => |child_ty| {
                    dst_ref.optional.analyte.null_safety = .{ .non_null = meta };
                    applyInternedNullSafety(refinements, o.to, child_ty.to.*, meta);
                },
                .pointer => {
                    dst_ref.optional.analyte.null_safety = .{ .non_null = meta };
                    applyInternedNullSafety(refinements, o.to, src_ty, meta);
                },
                // e.g. undefined: whatever was there, it isn't known to be null anymore
                else => forgetKnown(refinements, dst_gid),
            },
            .pointer => |p| switch (src_ty) {
                .pointer => |child_ty| applyInternedNullSafety(refinements, p.info.to, child_ty.to.*, meta),
                else => {},
            },
            .pointer_union => {},
            .errorunion => |e| switch (src_ty) {
                .errorunion => |child_ty| applyInternedNullSafety(refinements, e.to, child_ty.to.*, meta),
                else => {},
            },
            .@"struct" => |s| switch (src_ty) {
                .@"struct" => |struct_ty| {
                    for (s.fields, 0..) |field_gid, i| {
                        if (i >= struct_ty.fields.len) break;
                        applyInternedNullSafety(refinements, field_gid, struct_ty.fields[i], meta);
                    }
                },
                .array => |array_ty| for (s.fields) |field_gid| applyInternedNullSafety(refinements, field_gid, array_ty.to.*, meta),
                else => {},
            },
            .@"union" => |u| switch (src_ty) {
                .@"union" => |union_ty| {
                    for (u.fields, 0..) |maybe_field_gid, i| {
                        const field_gid = maybe_field_gid orelse continue;
                        if (i >= union_ty.variants.len) break;
                        applyInternedNullSafety(refinements, field_gid, union_ty.variants[i], meta);
                    }
                },
                else => {},
            },
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// aggregate_init creates a struct/array from element values.
    /// Copy null_safety state from each source element to the corresponding field.
    pub fn aggregate_init(state: State, index: usize, params: tag.AggregateInit) !void {
        const result_gid = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(result_gid);

        switch (result_ref.*) {
            .@"struct" => |s| {
                // For structs: copy null_safety from each source element to corresponding field
                for (s.fields, 0..) |field_gid, i| {
                    if (i < params.elements.len) {
                        const src = params.elements[i];
                        copyNullSafetyState(state, field_gid, src);
                    }
                }
            },
            else => {},
        }
    }

    /// Copy null_safety state from a source to a destination refinement.
    fn copyNullSafetyState(state: State, dst_gid: Gid, src: tag.Src) void {
        const src_gid: ?Gid = switch (src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| {
                // Codegen only tells the type of an element if it is null
                if (interned.ty == .null) applyInternedNullSafety(state.refinements, dst_gid, interned.ty, state.ctx.meta);
                return;
            },
            .fnptr => null, // Function pointers are never null optionals
        };

        if (src_gid == null) return;

        // Copy analyte state recursively from source to destination
        copyNullSafetyStateRecursive(state.refinements, dst_gid, src_gid.?);
    }

    /// Recursively copy null_safety state from source GID to destination GID.
    fn copyNullSafetyStateRecursive(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        copyNullSafetyStateRecursiveOnce(refinements, dst_gid, src_gid, &followed);
    }

    fn copyNullSafetyStateRecursiveOnce(refinements: *Refinements, dst_gid: Gid, src_gid: Gid, followed: *Refinements.Followed) void {
        const src_ref = refinements.at(src_gid);
        const dst_ref = refinements.at(dst_gid);

        // Copy null_safety analyte based on type
        switch (dst_ref.*) {
            .optional => |*o| {
                o.analyte.null_safety = switch (src_ref.*) {
                    .optional => |so| so.analyte.null_safety,
                    // The source is e.g. an array whose elements are tracked, and `dst_gid` only a stand-in that
                    // the pointer to it won't refer to
                    else => .{ .unknown = {} },
                };
                if (src_ref.* == .optional) {
                    copyNullSafetyStateRecursiveOnce(refinements, o.to, src_ref.optional.to, followed);
                }
            },
            .pointer => |p| {
                // Pointers don't have null_safety, but recurse to pointee
                if (src_ref.* == .pointer) {
                    if (followed.isFirstPair(p.info.to, src_ref.pointer.info.to)) copyNullSafetyStateRecursiveOnce(refinements, p.info.to, src_ref.pointer.info.to, followed);
                }
            },
            .pointer_union => {},
            .errorunion => |e| {
                if (src_ref.* == .errorunion) {
                    copyNullSafetyStateRecursiveOnce(refinements, e.to, src_ref.errorunion.to, followed);
                }
            },
            .@"struct" => |s| {
                if (src_ref.* == .@"struct") {
                    const src_s = src_ref.@"struct";
                    for (s.fields, 0..) |field_gid, i| {
                        if (i < src_s.fields.len) {
                            copyNullSafetyStateRecursiveOnce(refinements, field_gid, src_s.fields[i], followed);
                        }
                    }
                }
            },
            .@"union" => |u| {
                if (src_ref.* == .@"union") {
                    const src_u = src_ref.@"union";
                    for (u.fields, 0..) |maybe_field, i| {
                        const field_gid = maybe_field orelse continue;
                        if (i < src_u.fields.len) {
                            if (src_u.fields[i]) |src_field| {
                                copyNullSafetyStateRecursiveOnce(refinements, field_gid, src_field, followed);
                            }
                        }
                    }
                }
            },
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    // =========================================================================
    // Known null and proven non-null
    //
    // A branch that needs the value of a known-null optional isn't analyzed, and neither is
    // the branch for null of an optional that is proven to hold a value. So a state of `.null` or
    // `.proven_non_null` that is out of date hides errors. Everything that can write
    // an optional without going through `store` must forget it.
    // =========================================================================

    /// Whether branches can be skipped because of this state.
    fn isKnown(self: @This()) bool {
        return self == .null or self == .proven_non_null;
    }

    /// The state to continue with if the optional may have changed.
    fn withoutProof(self: @This()) NullSafety {
        return switch (self) {
            .null, .unknown => .{ .unknown = {} },
            .non_null, .proven_non_null => |meta| .{ .non_null = meta },
        };
    }

    /// Forget what is known about every optional in this memory. What it points to is separate memory.
    fn forgetKnown(refinements: *Refinements, gid: Gid) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .optional => |*o| {
                if (o.analyte.null_safety) |ns| {
                    o.analyte.null_safety = ns.withoutProof();
                }
                forgetKnown(refinements, o.to);
            },
            .errorunion => |e| forgetKnown(refinements, e.to),
            .@"struct" => |s| for (s.fields) |field| forgetKnown(refinements, field),
            .@"union" => |u| for (u.fields) |maybe_field| {
                forgetKnown(refinements, maybe_field orelse continue); // inactive variant
            },
            .scalar, .pointer, .pointer_union, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    fn holdsKnownState(refinements: *Refinements, gid: Gid) bool {
        return switch (refinements.at(gid).*) {
            .optional => |o| (o.analyte.null_safety != null and o.analyte.null_safety.?.isKnown()) or holdsKnownState(refinements, o.to),
            .errorunion => |e| holdsKnownState(refinements, e.to),
            .@"struct" => |s| for (s.fields) |field| {
                if (holdsKnownState(refinements, field)) break true;
            } else false,
            .@"union" => |u| for (u.fields) |maybe_field| {
                if (holdsKnownState(refinements, maybe_field orelse continue)) break true; // skips inactive variants
            } else false,
            .scalar, .pointer, .pointer_union, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => false,
        };
    }

    /// Whether this memory is part of an array element. All elements share one refinement.
    fn isInRegion(refinements: *Refinements, gid: Gid) bool {
        const value = refinements.at(gid);
        const has_separate_elements = value.* == .@"struct" and value.@"struct".hasSeparateElements();
        if (value.getMultiplicity() == .region and !has_separate_elements) return true;
        for (refinements.list.items, 0..) |ref, container| {
            const contains = switch (ref) {
                .optional => |o| o.to == gid,
                .errorunion => |e| e.to == gid,
                .@"struct" => |s| std.mem.indexOfScalar(Gid, s.fields, gid) != null,
                .@"union" => |u| std.mem.indexOfScalar(?Gid, u.fields, gid) != null,
                else => false,
            };
            if (contains and isInRegion(refinements, @intCast(container))) return true;
        }
        return false;
    }

    /// The state of an array element is that of the last one written, and a load through a
    /// pointer union can come from any of its targets. What is known there says nothing certain
    /// about the value that was loaded.
    pub fn load(state: State, index: usize, params: tag.Load) !void {
        const refinements = state.refinements;
        const result_gid = state.results[index].refinement orelse return; // loads through function pointers have no result
        if (!holdsKnownState(refinements, result_gid)) return;
        const ptr_gid = switch (params.ptr) {
            .inst => |inst| state.results[inst].refinement.?,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return, // a constant doesn't change
            .fnptr => return, // no result
        };
        const is_ambiguous = switch (refinements.at(ptr_gid).*) {
            .pointer => |p| isInRegion(refinements, p.info.to),
            .pointer_union => |p| p.members.len > 1 or isInRegion(refinements, p.members[0].to),
            else => |t| std.debug.panic("null_safety.load: expected pointer, got {s}", .{@tagName(t)}),
        };
        if (is_ambiguous) forgetKnown(refinements, result_gid);
    }

    pub fn array_elem_val(state: State, index: usize, params: tag.ArrayElemVal) !void {
        if (isOneElement(state, params.base, params.index.resolve(state.refinements))) return;
        forgetKnown(state.refinements, state.results[index].refinement.?);
    }

    /// Whether the index can only be one element, which has a state of its own, of one array or a
    /// pointer to it.
    fn isOneElement(state: State, base: tag.Src, index: tag.ElementIndex) bool {
        if (base != .inst) return false; // a constant, whose elements aren't looked up
        const base_ref = state.refinements.at(state.results[base.inst].refinement orelse return false); // not tracked
        const array = if (base_ref.* == .pointer) state.refinements.at(base_ref.pointer.info.to) else base_ref;
        return array.* == .@"struct" and array.@"struct".hasSeparateElements() and index.fieldOf(array.@"struct") != null;
    }

    /// The copied values aren't tracked per destination.
    pub fn memcpy(state: State, index: usize, params: tag.Memcpy) !void {
        _ = index;
        forgetTargets(state, params.dest);
    }

    pub fn memmove(state: State, index: usize, params: tag.Memmove) !void {
        _ = index;
        forgetTargets(state, params.dest);
    }

    pub fn memset(state: State, index: usize, params: tag.Memset) !void {
        _ = index;
        forgetTargets(state, params.dest);
    }

    fn forgetTargets(state: State, ptr: tag.Src) void {
        const ptr_gid = switch (ptr) {
            .inst => |inst| state.results[inst].refinement.?,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return, // not tracked
            .fnptr => return, // functions aren't written
        };
        switch (state.refinements.at(ptr_gid).*) {
            .pointer => |p| forgetKnown(state.refinements, p.info.to),
            .pointer_union => |p| for (p.members) |member| forgetKnown(state.refinements, member.to),
            else => {}, // an array that isn't accessed through a pointer
        }
    }

    /// Codegen doesn't say what an atomic operation writes. The only optionals it can write are pointers.
    pub fn atomic_write(state: State) void {
        for (state.refinements.list.items) |*ref| {
            if (ref.* != .optional) continue;
            const ns = ref.optional.analyte.null_safety orelse continue; // not initialized yet
            if (!ns.isKnown()) continue;
            switch (state.refinements.at(ref.optional.to).*) {
                .scalar, .@"struct", .@"union", .optional, .errorunion, .void => {},
                else => ref.optional.analyte.null_safety = ns.withoutProof(),
            }
        }
    }

    /// CLR doesn't see what a C function does with the memory it can reach.
    fn forgetReachable(refinements: *Refinements, gid: Gid, visited: *std.AutoHashMap(Gid, void)) !void {
        if ((try visited.getOrPut(gid)).found_existing) return;
        switch (refinements.at(gid).*) {
            .optional => |*o| {
                if (o.analyte.null_safety) |ns| {
                    o.analyte.null_safety = ns.withoutProof();
                }
                try forgetReachable(refinements, o.to, visited);
            },
            .pointer => |p| try forgetReachable(refinements, p.info.to, visited),
            .pointer_union => |p| for (p.members) |member| try forgetReachable(refinements, member.to, visited),
            .errorunion => |e| try forgetReachable(refinements, e.to, visited),
            .@"struct" => |s| for (s.fields) |field| try forgetReachable(refinements, field, visited),
            .@"union" => |u| for (u.fields) |maybe_field| {
                try forgetReachable(refinements, maybe_field orelse continue, visited); // inactive variant
            },
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// A returned constant is as null or non-null as it is in the source.
    pub fn init_interned_return(refinements: *Refinements, gid: Gid, ty: tag.Type, ctx: *Context) void {
        applyInternedNullSafety(refinements, gid, ty, ctx.meta);
    }

    /// A known-null optional holds no payload, so whatever its payload slot
    /// contains must not take part in a merge.
    pub fn payload_absent(refinements: *Refinements, gid: Gid) bool {
        const ref = refinements.at(gid);
        if (ref.* != .optional) return false;
        const null_safety = ref.optional.analyte.null_safety orelse return false;
        return null_safety == .null;
    }

    pub fn payload_present(refinements: *Refinements, gid: Gid) bool {
        const null_safety = refinements.at(gid).optional.analyte.null_safety orelse return false; // not checked
        return null_safety == .proven_non_null; // `.non_null` can be an assumption
    }

    /// Merge null_safety states for a single optional node.
    /// Called by tag.splatMerge which handles the tree traversal.
    pub fn merge(
        ctx: *Context,
        comptime merge_tag: anytype,
        refinements: *Refinements,
        orig_gid: Gid,
        branches: []const ?State,
        branch_gids: []const ?Gid,
    ) !void {
        _ = merge_tag;
        const orig_ref = refinements.at(orig_gid);

        // Only optionals have null_safety
        if (orig_ref.* != .optional) return;
        const o = &orig_ref.optional;

        // Fold null_safety across all reachable branches
        var result: ?NullSafety = null;
        for (branches, branch_gids) |branch_opt, branch_gid_opt| {
            const branch = branch_opt orelse continue;
            const branch_gid = branch_gid_opt orelse continue;
            const branch_ref = branch.refinements.at(branch_gid);
            // A branch can hold the value itself, e.g. a returned function pointer
            const branch_ns: NullSafety = if (branch_ref.* == .optional)
                branch_ref.optional.analyte.null_safety orelse continue // not initialized
            else
                .{ .non_null = ctx.meta };
            if (result) |current| {
                result = mergeNullStates(current, branch_ns);
            } else {
                result = branch_ns;
            }
        }
        if (result) |r| {
            o.analyte.null_safety = r;
        }
    }

    /// The optional at `dst_gid` now stands for the one at `src_gid` too. Nothing is known about an
    /// element that wasn't assigned yet, so the state of the other one stays.
    pub fn absorb_value(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const dst = refinements.at(dst_gid);
        const src = refinements.at(src_gid);
        if (dst.* != .optional or src.* != .optional) return;
        var src_state = src.optional.analyte.null_safety orelse return; // not initialized
        var dst_state = dst.optional.analyte.null_safety orelse src_state;
        if (src_state != .proven_non_null or dst_state != .proven_non_null) {
            // Only one of them is proven, which says nothing about both
            if (src_state == .proven_non_null) src_state = src_state.withoutProof();
            if (dst_state == .proven_non_null) dst_state = dst_state.withoutProof();
        }
        dst.optional.analyte.null_safety = if (dst_state == .unknown and src_state == .non_null)
            src_state
        else if (dst_state == .non_null and src_state == .unknown)
            dst_state
        else
            mergeNullStates(dst_state, src_state);
    }

    fn mergeNullStates(a: NullSafety, b: NullSafety) NullSafety {
        // Same tag - keep it
        if (std.meta.activeTag(a) == std.meta.activeTag(b)) {
            return a;
        }
        // Both hold a value, but it isn't proven on every path
        if (a == .non_null and b == .proven_non_null) return a;
        if (a == .proven_non_null and b == .non_null) return b;
        // Different states - reset to unknown (requires re-check)
        return .{ .unknown = {} };
    }

    /// Initialize the null state on a global variable refinement.
    /// If is_null is true and the gid points to an optional, marks it as known null.
    pub fn init_global(refinements: *Refinements, ptr_gid: Gid, pointee_gid: Gid, ctx: *Context, is_undefined: bool, is_null_opt: bool, loc: tag.GlobalLocation, field_info: ?tag.GlobalFieldInfo) void {
        _ = ptr_gid; // Unused by null_safety
        _ = ctx;
        _ = is_undefined; // Handled by undefined_safety.init_global
        _ = field_info; // Handled by fieldparentptr_safety.init_global
        const gid = pointee_gid;

        // Only optionals can be marked as null
        const ref = refinements.at(gid);
        if (ref.* != .optional) return initMissingOptionals(refinements, gid);
        initMissingOptionals(refinements, ref.optional.to);

        // Mark based on is_null_opt
        if (is_null_opt) {
            ref.optional.analyte.null_safety = .{ .null = .{
                .function = "",
                .file = loc.file,
                .line = loc.line,
                .column = loc.column,
            } };
        } else {
            ref.optional.analyte.null_safety = .{ .non_null = .{
                .function = "",
                .file = loc.file,
                .line = loc.line,
                .column = loc.column,
            } };
        }
    }

    /// Set the state that an optional inside of a global starts with, which is known. `is_null_opt` is
    /// null if the optional stands for several array elements, and only some of them are null.
    pub fn init_global_optional(refinements: *Refinements, gid: Gid, is_null_opt: ?bool, loc: tag.GlobalLocation) void {
        const meta: Meta = .{ .function = "", .file = loc.file, .line = loc.line, .column = loc.column };
        const analyte = &refinements.at(gid).optional.analyte;
        const known = is_null_opt orelse {
            analyte.null_safety = .{ .unknown = {} };
            return;
        };
        analyte.null_safety = if (known) .{ .null = meta } else .{ .proven_non_null = meta };
    }

    // =========================================================================
    // Runtime Call Filter
    // =========================================================================

    /// Runtime call filter for null safety.
    /// Returns true if intercepted (handled), false to continue with normal execution.
    pub fn call(
        state: State,
        index: usize,
        return_type: tag.Type,
        args: []const tag.Src,
        fqn: []const u8,
    ) anyerror!bool {
        _ = return_type;
        for (args) |arg| passGlobalOn(state, arg);

        if (gates.isExtern(fqn)) {
            var visited = std.AutoHashMap(Gid, void).init(state.ctx.allocator);
            defer visited.deinit();
            for (args) |arg| {
                const gid = switch (arg) {
                    .inst => |inst| state.results[inst].refinement.?,
                    .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse continue, // a constant
                    .fnptr => continue, // functions aren't written
                };
                try forgetReachable(state.refinements, gid, &visited);
            }
        }

        if (gates.isHashMapGetIndex(fqn)) {
            const result_gid = state.results[index].refinement orelse return true;
            initOptionalsUnknown(state.refinements, result_gid);
            return true;
        }

        if (gates.isHashMapGetPtr(fqn)) {
            const result_gid = state.results[index].refinement orelse return false;
            const result = state.refinements.at(result_gid);
            if (result.* == .optional) result.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
            return false;
        }

        if (gates.isHashMapFieldIteratorNext(fqn)) {
            const result_gid = state.results[index].refinement orelse return false;
            const result = state.refinements.at(result_gid);
            if (result.* == .optional) result.optional.analyte.null_safety = .{ .non_null = state.ctx.meta };
            return false;
        }

        if (gates.isHashMapIteratorNext(fqn)) {
            const result_gid = state.results[index].refinement orelse return false;
            initOptionalsUnknown(state.refinements, result_gid);
            return false;
        }

        if (gates.isHashMapStorageMutator(fqn)) {
            if (gates.isHashMapManagedPut(fqn) and args.len > 0) {
                markHashMapManagedStorageNonNull(state, args[0]);
            }
            return true;
        }

        return false;
    }

    /// Handle alloc - initialize null_safety on any optionals in the allocated type.
    pub fn alloc(state: State, index: usize, params: tag.Alloc) !void {
        _ = params;
        const ptr_gid = state.results[index].refinement.?;
        const pointee_gid = state.refinements.at(ptr_gid).pointer.info.to;
        initOptionalsUnknown(state.refinements, pointee_gid);
    }

    /// Traverse structure and set null_safety = .unknown on all optionals.
    /// The type of a global doesn't say which of the optionals inside it are null, which
    /// `init_global_optional` sets later. Those that already have a state can belong to a field or
    /// another global.
    fn initMissingOptionals(refinements: *Refinements, gid: Gid) void {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        initMissingOptionalsOnce(refinements, gid, &followed);
    }

    fn initMissingOptionalsOnce(refinements: *Refinements, gid: Gid, followed: *Refinements.Followed) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar, .allocator, .hashmap, .fnptr, .void, .noreturn, .unimplemented, .recursive => {},
            .optional => |o| {
                if (ref.optional.analyte.null_safety == null) ref.optional.analyte.null_safety = .{ .unknown = {} };
                initMissingOptionalsOnce(refinements, o.to, followed);
            },
            .pointer => |p| if (followed.isFirst(p.info.to)) initMissingOptionalsOnce(refinements, p.info.to, followed),
            .pointer_union => |p| for (p.members) |member| if (followed.isFirst(member.to)) initMissingOptionalsOnce(refinements, member.to, followed),
            .errorunion => |e| initMissingOptionalsOnce(refinements, e.to, followed),
            .@"struct" => |s| for (s.fields) |field_gid| initMissingOptionalsOnce(refinements, field_gid, followed),
            .@"union" => |u| for (u.fields) |maybe_field_gid| {
                const field_gid = maybe_field_gid orelse continue; // not the active field
                initMissingOptionalsOnce(refinements, field_gid, followed);
            },
        }
    }

    fn initOptionalsUnknown(refinements: *Refinements, gid: Gid) void {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        initOptionalsUnknownOnce(refinements, gid, &followed);
    }

    fn initOptionalsUnknownOnce(refinements: *Refinements, gid: Gid, followed: *Refinements.Followed) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar, .allocator, .hashmap, .fnptr, .void, .noreturn, .unimplemented, .recursive => {},
            .optional => |o| {
                ref.optional.analyte.null_safety = .{ .unknown = {} };
                initOptionalsUnknownOnce(refinements, o.to, followed);
            },
            .pointer => |p| if (followed.isFirst(p.info.to)) initOptionalsUnknownOnce(refinements, p.info.to, followed),
            .pointer_union => |p| {
                for (p.members) |member| if (followed.isFirst(member.to)) initOptionalsUnknownOnce(refinements, member.to, followed);
            },
            .errorunion => |e| initOptionalsUnknownOnce(refinements, e.to, followed),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    initOptionalsUnknownOnce(refinements, field_gid, followed);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        initOptionalsUnknownOnce(refinements, field_gid, followed);
                    }
                }
            },
        }
    }
};

/// Validate that a refinement conforms to null_safety rules:
/// - MUST EXIST: .optional
/// - MUST BE NULL: .scalar, .pointer, .errorunion, .struct, .union, .recursive, .fnptr, .allocator
/// - NO ANALYTE: .void, .noreturn, .unimplemented
pub fn testValid(refinement: Refinements.Refinement) void {
    switch (refinement) {
        // null_safety must exist on optionals
        .optional => |o| {
            if (o.analyte.null_safety == null) {
                std.debug.panic("null_safety must be set on optionals", .{});
            }
        },
        // null_safety must be null on non-optional types
        .scalar => |s| {
            if (s.analyte.null_safety != null) {
                std.debug.panic("null_safety should only exist on optionals, got scalar", .{});
            }
        },
        .allocator => |a| {
            if (a.analyte.null_safety != null) {
                std.debug.panic("null_safety should only exist on optionals, got allocator", .{});
            }
        },
        .hashmap => |h| {
            if (h.analyte.null_safety != null) {
                std.debug.panic("null_safety should only exist on optionals, got hashmap", .{});
            }
        },
        .pointer => |pointer| {
            if (pointer.analyte.null_safety != null) {
                std.debug.panic("null_safety should only exist on optionals, got pointer", .{});
            }
        },
        .pointer_union => |pointer_union| {
            if (pointer_union.analyte.null_safety != null) std.debug.panic("null_safety should only exist on optionals, got pointer union", .{});
        },
        inline .errorunion, .@"struct", .@"union", .recursive, .fnptr => |data, t| {
            if (data.analyte.null_safety != null) {
                std.debug.panic("null_safety should only exist on optionals, got {s}", .{@tagName(t)});
            }
        },
        .void, .noreturn, .unimplemented => {},
    }
}
