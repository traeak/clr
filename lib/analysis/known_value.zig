const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Gid = Refinements.Gid;
const core = @import("../core.zig");
const tag = @import("../tag.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const gates = @import("gates.zig");

/// KnownValue tracks integers and booleans in the fields of structs on the stack, e.g. the position of an
/// iterator. If a condition is known, only the branch that runs is analyzed, so a value that is out of date
/// hides errors. That is why it is only kept as long as CLR sees everything that can change it:
///
/// - A scalar without this state isn't tracked, and stores don't change that. This goes for everything but
///   the fields of a struct variable, e.g. for other variables, globals, array elements and the heap.
/// - Memory that is reached through a cast pointer or by a C function isn't tracked anymore.
/// - What CLR doesn't follow, like atomic operations, makes values unknown.
///
/// The results of instructions have this state as well, if they are known.
pub const KnownValue = union(enum) {
    /// A tracked field that can have any value
    unknown: void,
    /// Booleans are 0 or 1
    known: i64,

    pub fn initModule(allocator: std.mem.Allocator) !void {
        _ = allocator;
    }

    pub fn deinitModule() void {}

    /// Trivial copy - no heap allocations to duplicate.
    pub fn copy(self: @This(), allocator: std.mem.Allocator) error{OutOfMemory}!@This() {
        _ = allocator;
        return self;
    }

    pub fn hash(self: @This(), hasher: *std.hash.Wyhash) void {
        hasher.update(&.{@intFromEnum(self)});
        if (self == .known) hasher.update(std.mem.asBytes(&self.known));
    }

    // =========================================================================
    // Reading values
    // =========================================================================

    /// Null if this isn't a scalar, or its value isn't known.
    pub fn known_value(refinements: *Refinements, gid: Gid) ?i64 {
        const ref = refinements.at(gid);
        if (ref.* != .scalar) return null;
        const state = ref.scalar.analyte.known_value orelse return null; // not tracked
        return switch (state) {
            .unknown => null,
            .known => |value| value,
        };
    }

    fn valueOf(state: State, src: tag.Src) ?i64 {
        return switch (src) {
            .inst => |inst| known_value(state.refinements, state.results[inst].refinement orelse return null), // has no value
            .interned => |interned| interned.value,
            .fnptr => null,
        };
    }

    fn fromValue(value: ?i64) KnownValue {
        return if (value) |known| .{ .known = known } else .unknown;
    }

    fn setResult(state: State, index: usize, value: ?i64) void {
        const known = value orelse return; // a new result has no state
        state.refinements.at(state.results[index].refinement.?).scalar.analyte.known_value = .{ .known = known };
    }

    // =========================================================================
    // Which memory is tracked
    // =========================================================================

    const Change = enum { forget, untrack };

    /// Change the state of every scalar in this memory. What it points to is separate memory.
    fn change(refinements: *Refinements, gid: Gid, comptime how: Change) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => |*s| switch (how) {
                .forget => if (s.analyte.known_value != null) {
                    s.analyte.known_value = .unknown;
                },
                .untrack => s.analyte.known_value = null,
            },
            .@"struct" => |s| for (s.fields) |field| change(refinements, field, how),
            .optional => |o| change(refinements, o.to, how),
            .errorunion => |e| change(refinements, e.to, how),
            .@"union" => |u| for (u.fields) |maybe_field| {
                change(refinements, maybe_field orelse continue, how); // inactive variant
            },
            .pointer, .pointer_union, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// Start to track the fields of a new struct. A scalar on its own isn't tracked, nor is memory that can be
    /// written as a whole or as something else: packed structs, unions and what optionals hold.
    fn trackFields(refinements: *Refinements, gid: Gid, ty: tag.Type) void {
        if (ty != .@"struct" or ty.@"struct".is_packed or ty.@"struct".multiplicity == .region) return;
        for (refinements.at(gid).@"struct".fields, ty.@"struct".fields) |field_gid, field_ty| switch (field_ty) {
            .scalar => |t| if (t.multiplicity == .single) {
                refinements.at(field_gid).scalar.analyte.known_value = .unknown;
            },
            .@"struct" => trackFields(refinements, field_gid, field_ty),
            else => {},
        };
    }

    /// Storing also copies the state of what optionals and unions hold, but that isn't tracked.
    fn untrackWrapped(refinements: *Refinements, gid: Gid) void {
        switch (refinements.at(gid).*) {
            .@"struct" => |s| for (s.fields) |field| {
                if (s.is_array) change(refinements, field, .untrack) else untrackWrapped(refinements, field);
            },
            .optional, .errorunion, .@"union" => change(refinements, gid, .untrack),
            else => {}, // holds nothing
        }
    }

    fn changeTargets(refinements: *Refinements, ptr_gid: Gid, comptime how: Change) void {
        switch (refinements.at(ptr_gid).*) {
            .pointer => |p| change(refinements, p.info.to, how),
            .pointer_union => |p| for (p.members) |member| change(refinements, member.to, how),
            else => {}, // an array that isn't accessed through a pointer
        }
    }

    /// Everything that a function can reach from an argument.
    fn changeReachable(refinements: *Refinements, gid: Gid, comptime how: Change) !void {
        var reached = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer reached.deinit();
        try Refinements.Refinement.collectReachableGids(refinements.at(gid).*, refinements, &reached);
        var it = reached.keyIterator();
        while (it.next()) |reachable| {
            const ref = refinements.at(reachable.*);
            if (ref.* == .scalar) change(refinements, reachable.*, how);
        }
    }

    pub fn alloc(state: State, index: usize, params: tag.Alloc) !void {
        const ptr_gid = state.results[index].refinement.?;
        trackFields(state.refinements, state.refinements.at(ptr_gid).pointer.info.to, params.ty);
    }

    /// The result of a function that returns a struct is built up like a variable.
    pub fn ret_ptr(state: State, index: usize, params: tag.RetPtr) !void {
        const ptr_gid = state.results[index].refinement.?;
        trackFields(state.refinements, state.refinements.at(ptr_gid).pointer.info.to, params.ty);
    }

    pub fn aggregate_init(state: State, index: usize, params: tag.AggregateInit) !void {
        const result_gid = state.results[index].refinement.?;
        trackFields(state.refinements, result_gid, params.ty);
        if (params.ty != .@"struct" or params.ty.@"struct".is_packed or params.ty.@"struct".multiplicity == .region) return;
        for (state.refinements.at(result_gid).@"struct".fields, params.elements) |field_gid, element| {
            assign(state, field_gid, element);
        }
    }

    // =========================================================================
    // Writing memory
    // =========================================================================

    fn assign(state: State, dst_gid: Gid, src: tag.Src) void {
        const refinements = state.refinements;
        const src_gid: ?Gid = switch (src) {
            .inst => |inst| state.results[inst].refinement,
            .interned, .fnptr => null, // the values inside of a constant struct aren't known
        };
        if (src_gid) |gid| return copyValues(refinements, dst_gid, gid);
        change(refinements, dst_gid, .forget);
        const dst = refinements.at(dst_gid);
        if (dst.* == .scalar and dst.scalar.analyte.known_value != null) dst.scalar.analyte.known_value = fromValue(valueOf(state, src));
    }

    fn copyValues(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const dst = refinements.at(dst_gid);
        const src = refinements.at(src_gid).*;
        switch (dst.*) {
            .scalar => |*s| if (s.analyte.known_value != null) {
                s.analyte.known_value = fromValue(known_value(refinements, src_gid));
            },
            .@"struct" => |s| {
                if (src != .@"struct" or src.@"struct".is_array != s.is_array or src.@"struct".fields.len != s.fields.len) {
                    return change(refinements, dst_gid, .forget);
                }
                for (s.fields, src.@"struct".fields) |dst_field, src_field| copyValues(refinements, dst_field, src_field);
            },
            // Store replaces the content of these
            else => change(refinements, dst_gid, .forget),
        }
    }

    pub fn store(state: State, index: usize, params: tag.Store) !void {
        _ = index;
        const refinements = state.refinements;
        const ptr_gid = switch (params.ptr) {
            .inst => |inst| state.results[inst].refinement orelse return, // not tracked
            // Globals aren't tracked, but their pointers can be used anywhere
            .interned, .fnptr => return untrackStored(state, params.src),
        };
        if (!pointsToStack(refinements, ptr_gid)) try untrackStored(state, params.src);
        switch (refinements.at(ptr_gid).*) {
            .pointer => |p| assign(state, p.info.to, params.src),
            // Only one of them gets the value
            .pointer_union => |p| for (p.members) |member| change(refinements, member.to, .forget),
            else => {}, // an integer that was cast to a pointer
        }
    }

    fn untrackStored(state: State, src: tag.Src) !void {
        if (src != .inst) return; // points to globals
        try changeReachable(state.refinements, state.results[src.inst].refinement orelse return, .untrack); // has no value
    }

    fn pointsToStack(refinements: *Refinements, ptr_gid: Gid) bool {
        const targets: []const Refinements.Refinement.PointerInfo = switch (refinements.at(ptr_gid).*) {
            .pointer => |*p| (&p.info)[0..1],
            .pointer_union => |p| p.members,
            else => return false, // unknown
        };
        for (targets) |target| switch (refinements.at(target.to).*) {
            .void, .noreturn, .unimplemented => return false, // unknown
            inline else => |data| if (data.analyte.memory_safety == null or data.analyte.memory_safety.? != .stack) return false,
        };
        return true;
    }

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
        if (ptr != .inst) return; // globals aren't tracked
        changeTargets(state.refinements, state.results[ptr.inst].refinement orelse return, .forget); // not tracked
    }

    /// Make every value unknown. Used for atomic operations and assembly, because codegen doesn't say what they
    /// write and other threads can write before them, for functions that aren't known, and for loops that
    /// don't end within a number of runs.
    pub fn forget_values(refinements: *Refinements) void {
        for (refinements.list.items) |*ref| {
            if (ref.* == .scalar and ref.scalar.analyte.known_value != null) ref.scalar.analyte.known_value = .unknown;
        }
    }

    /// An argument of a call that isn't followed, because an analysis has its own model of the function.
    pub fn call_not_followed(refinements: *Refinements, arg_gid: Gid) !void {
        try changeReachable(refinements, arg_gid, .forget);
    }

    /// Runtime call filter. Never intercepts a call.
    pub fn call(state: State, index: usize, return_type: tag.Type, args: []const tag.Src, fqn: []const u8) anyerror!bool {
        _ = index;
        _ = return_type;
        // C functions can keep the pointer, and the bytes of a value can be written later
        if (gates.isExtern(fqn)) forget_values(state.refinements); // it can also have an older pointer
        if (!gates.isExtern(fqn) and !gates.isMemAsBytes(fqn)) return false;
        for (args) |arg| {
            if (arg != .inst) continue; // globals aren't tracked
            try changeReachable(state.refinements, state.results[arg.inst].refinement orelse continue, .untrack); // has no value
        }
        return false;
    }

    // =========================================================================
    // Results of instructions
    // =========================================================================

    /// A cast pointer can write the memory as something else, at any time. The value of a cast
    /// integer can be another one.
    pub fn bitcast(state: State, index: usize, params: tag.Bitcast) !void {
        const refinements = state.refinements;
        const result_gid = state.results[index].refinement orelse return; // nothing is known about the source either
        if (params.src != .inst) return; // globals aren't tracked, and constants aren't cast at runtime
        const targets: []const Refinements.Refinement.PointerInfo = switch (refinements.at(result_gid).*) {
            .pointer => |*p| (&p.info)[0..1],
            .pointer_union => |p| p.members,
            else => {
                change(refinements, result_gid, .untrack);
                // All integers that fit both types have the same bits in them
                if (params.int) |int| if (valueOf(state, params.src)) |value| if (int.fits(value)) setResult(state, index, value);
                if (refinements.at(result_gid).* == .optional) try changeReachable(refinements, result_gid, .untrack);
                return;
            },
        };
        if (params.ty != .pointer) return changeReachable(refinements, result_gid, .untrack);
        for (targets) |target| if (!isSameType(refinements, target.to, params.ty.pointer.to.*)) change(refinements, target.to, .untrack);
    }

    /// Whether the memory is still accessed as what it is, as far as tracked fields are concerned. The type
    /// of a scalar isn't known here.
    fn isSameType(refinements: *Refinements, gid: Gid, ty: tag.Type) bool {
        return switch (refinements.at(gid).*) {
            .@"struct" => |s| !s.is_array and ty == .@"struct" and ty.@"struct".type_id == s.type_id,
            .pointer, .pointer_union => true, // contains no scalars
            else => false,
        };
    }

    /// What is loaded can come from one of several places.
    pub fn load(state: State, index: usize, params: tag.Load) !void {
        const refinements = state.refinements;
        const result_gid = state.results[index].refinement orelse return; // loads through function pointers have no result
        if (!holdsKnown(refinements, result_gid)) return;
        if (params.ptr != .inst) return change(refinements, result_gid, .forget);
        const is_ambiguous = switch (refinements.at(state.results[params.ptr.inst].refinement.?).*) {
            .pointer => |p| sharesMemory(refinements, p.info.to),
            else => true,
        };
        if (is_ambiguous) change(refinements, result_gid, .forget);
    }

    fn holdsKnown(refinements: *Refinements, gid: Gid) bool {
        return switch (refinements.at(gid).*) {
            .scalar => known_value(refinements, gid) != null,
            .@"struct" => |s| for (s.fields) |field| {
                if (holdsKnown(refinements, field)) break true;
            } else false,
            .optional => |o| holdsKnown(refinements, o.to),
            .errorunion => |e| holdsKnown(refinements, e.to),
            .@"union" => |u| for (u.fields) |maybe_field| {
                if (holdsKnown(refinements, maybe_field orelse continue)) break true; // inactive variant
            } else false,
            .pointer, .pointer_union, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => false,
        };
    }

    /// Whether this memory is part of an array element, which can share one entity with others, or of a union.
    fn sharesMemory(refinements: *Refinements, gid: Gid) bool {
        const ref = refinements.at(gid);
        if (ref.* == .@"union" or ref.getMultiplicity() == .region) return true;
        if (ref.* == .@"struct" and ref.@"struct".is_array) return true;
        for (refinements.list.items, 0..) |container, container_gid| {
            const contains = switch (container) {
                .optional => |o| o.to == gid,
                .errorunion => |e| e.to == gid,
                .@"struct" => |s| std.mem.indexOfScalar(Gid, s.fields, gid) != null,
                .@"union" => |u| std.mem.indexOfScalar(?Gid, u.fields, gid) != null,
                else => false,
            };
            if (contains and sharesMemory(refinements, @intCast(container_gid))) return true;
        }
        return false;
    }

    pub fn array_elem_val(state: State, index: usize, params: tag.ArrayElemVal) !void {
        _ = params;
        change(state.refinements, state.results[index].refinement.?, .forget);
    }

    pub fn br(state: State, index: usize, params: tag.Br) !void {
        _ = index;
        if (params.src != .interned) return; // the state was copied with the value
        const value = params.src.interned.value orelse return; // not an integer
        const ref = state.refinements.at(state.results[params.block].refinement.?);
        if (ref.* == .scalar) ref.scalar.analyte.known_value = .{ .known = value };
    }

    fn cast(state: State, index: usize, params: tag.TransferOp) void {
        setResult(state, index, valueOf(state, params.src));
    }

    /// Pointers that are turned into something that isn't tracked as a pointer
    fn hidePointers(state: State, params: tag.TransferOp) !void {
        try untrackStored(state, params.src);
    }

    pub fn not(state: State, index: usize, params: anytype) !void {
        if (!params.is_bool) return;
        setResult(state, index, 1 - (valueOf(state, params.src) orelse return)); // not known
    }

    /// `+%` and `+|` have the same tag, but aren't marked.
    pub fn add(state: State, index: usize, params: anytype) !void {
        if (!params.is_exact) return;
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, std.math.add(i64, lhs, rhs) catch return); // too large to track
    }

    pub fn sub(state: State, index: usize, params: anytype) !void {
        if (!params.is_exact) return;
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, std.math.sub(i64, lhs, rhs) catch return); // too large to track
    }

    pub fn add_with_overflow(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setChecked(state, index, std.math.add(i64, lhs, rhs) catch return, params.int); // too large to track
    }

    pub fn sub_with_overflow(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setChecked(state, index, std.math.sub(i64, lhs, rhs) catch return, params.int); // too large to track
    }

    /// The result is a struct of the value and whether it overflowed. Nothing is known after an overflow.
    fn setChecked(state: State, index: usize, value: i64, maybe_int: ?core.IntType) void {
        const int = maybe_int orelse return; // e.g. a vector
        if (!int.fits(value)) return;
        const fields = state.refinements.at(state.results[index].refinement.?).@"struct".fields;
        state.refinements.at(fields[0]).scalar.analyte.known_value = .{ .known = value };
    }

    pub fn cmp_eq(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs == rhs));
    }

    pub fn cmp_neq(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs != rhs));
    }

    pub fn cmp_lt(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs < rhs));
    }

    pub fn cmp_lte(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs <= rhs));
    }

    pub fn cmp_gt(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs > rhs));
    }

    pub fn cmp_gte(state: State, index: usize, params: anytype) !void {
        const lhs, const rhs = operands(state, params) orelse return;
        setResult(state, index, @intFromBool(lhs >= rhs));
    }

    fn operands(state: State, params: anytype) ?struct { i64, i64 } {
        return .{ valueOf(state, params.lhs) orelse return null, valueOf(state, params.rhs) orelse return null };
    }

    // =========================================================================
    // Dispatch
    // =========================================================================

    /// Runs after each instruction. Every tag is listed, so that a new one that writes memory can't be
    /// forgotten: a value that is out of date hides errors.
    ///
    /// `store` and the tags that create memory have their own handlers, which run before pointers in the
    /// memory are updated.
    pub fn after_apply(state: State, index: usize, any_tag: tag.AnyTag) !void {
        switch (any_tag) {
            .store => |t| if (t.ptr == .inst) {
                const refinements = state.refinements;
                switch (refinements.at(state.results[t.ptr.inst].refinement orelse return).*) { // not tracked
                    .pointer => |p| untrackWrapped(refinements, p.info.to),
                    .pointer_union => |p| for (p.members) |member| untrackWrapped(refinements, member.to),
                    else => {}, // an integer that was cast to a pointer
                }
            },
            .aggregate_init => untrackWrapped(state.refinements, state.results[index].refinement.?),
            .intcast, .intcast_safe => |t| cast(state, index, t),
            .unwrap_errunion_err_ptr, .addrspace_cast, .c_va_arg, .c_va_copy => |t| try hidePointers(state, t),

            // Can write any memory, or let other threads do it
            .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release, .atomic_store_seq_cst => forget_values(state.refinements),
            .atomic_load, .atomic_rmw, .cmpxchg_weak, .cmpxchg_strong, .assembly => forget_values(state.refinements),
            .c_va_start, .c_va_end, .runtime_nav_ptr, .inferred_alloc, .inferred_alloc_comptime => forget_values(state.refinements),

            // These only write memory that isn't tracked: unions, optionals, error unions and vectors
            .set_union_tag, .errunion_payload_ptr_set, .optional_payload_ptr_set, .vector_store_elem => {},

            // A function that returns a constant can stand for a condition that isn't known, like a variable
            .ret_safe => {},

            // These have handlers above
            .alloc, .ret_ptr, .memcpy, .memmove, .memset, .memset_safe, .bitcast, .load, .br, .not => {},
            .array_elem_val, .slice_elem_val, .ptr_elem_val => {},
            .add, .sub, .add_with_overflow, .sub_with_overflow => {},
            .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => {},

            // These write no memory, and their result either is unknown or holds the values of an operand
            .noop, .arg, .dbg_stmt, .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .optional_payload,
            .optional_payload_ptr, .field_parent_ptr, .hashmap_header, .unwrap_errunion_payload,
            .bit_and, .bit_or, .xor, .bool_and, .bool_or, .min, .max, .mul, .div, .mod, .rem, .shl, .shr,
            .trunc, .ctz, .cmp_vector, .reduce, .select, .array_to_slice, .block, .cond_br, .switch_br,
            .loop_switch_br, .switch_dispatch, .loop, .repeat, .dbg_empty_stmt, .dbg_inline_block,
            .is_non_err, .is_non_null, .is_non_null_ptr, .is_null, .is_null_ptr, .noop_debug, .ptr_add,
            .ptr_sub, .ret_addr, .ret_load, .slice, .slice_len, .slice_ptr, .slice_elem_ptr,
            .stack_trace_frames, .struct_field_ptr, .struct_field_val, .ptr_elem_ptr, .mul_with_overflow,
            .@"try", .unreach, .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .wrap_errunion_err,
            .wrap_errunion_payload, .get_union_tag, .union_init, .is_named_enum_value, .splat,
            .wrap_optional, .ptr_slice_len_ptr, .ptr_slice_ptr_ptr, .is_err, .is_err_ptr, .is_non_err_ptr,
            .error_set_has_value, .fpext, .fptrunc, .int_from_float, .int_from_float_optimized,
            .int_from_float_safe, .int_from_float_optimized_safe, .float_from_int, .sqrt, .sin, .cos, .tan,
            .exp, .exp2, .log, .log2, .log10, .floor, .ceil, .round, .trunc_float, .neg, .abs, .popcount,
            .byte_swap, .bit_reverse, .clz, .try_cold, .try_ptr, .try_ptr_cold, .shl_with_overflow, .ret,
            .trap, .breakpoint, .prefetch, .set_err_return_trace, .save_err_return_trace_index,
            .err_return_trace, .frame_addr, .shuffle_one, .shuffle_two, .wasm_memory_grow,
            .wasm_memory_size, .work_group_id, .work_group_size, .work_item_id, .mul_add, .tag_name,
            .error_name => {},
        }
    }

    // =========================================================================
    // Merging
    // =========================================================================

    /// A value is only known afterwards if it is the same on every path.
    pub fn merge(
        ctx: *Context,
        comptime merge_tag: anytype,
        refinements: *Refinements,
        orig_gid: Gid,
        branches: []const ?State,
        branch_gids: []const ?Gid,
    ) !void {
        _ = ctx;
        _ = merge_tag;
        const orig = refinements.at(orig_gid);
        if (orig.* != .scalar) return;

        var result: ?KnownValue = null;
        var is_first = true;
        for (branches, branch_gids) |maybe_branch, maybe_gid| {
            const branch = maybe_branch orelse continue; // not reached
            const state: ?KnownValue = if (maybe_gid) |gid| state: {
                const ref = branch.refinements.at(gid).*;
                break :state if (ref == .scalar) ref.scalar.analyte.known_value else null;
            } else .unknown; // only another path has it
            result = if (is_first) state else combine(result, state);
            is_first = false;
        }
        if (!is_first) orig.scalar.analyte.known_value = result;
    }

    fn combine(maybe_a: ?KnownValue, maybe_b: ?KnownValue) ?KnownValue {
        const a = maybe_a orelse return null; // not tracked on this path
        const b = maybe_b orelse return null; // same
        return if (a == .known and b == .known and a.known == b.known) a else .unknown;
    }

    /// The scalar at `dst_gid` now stands for the one at `src_gid` too.
    pub fn absorb_value(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const dst = refinements.at(dst_gid);
        const src = refinements.at(src_gid);
        if (dst.* != .scalar) return;
        dst.scalar.analyte.known_value = combine(dst.scalar.analyte.known_value, if (src.* == .scalar) src.scalar.analyte.known_value else null);
    }
};

/// Validate that a refinement conforms to known_value rules: only scalars can have it.
pub fn testValid(refinement: Refinements.Refinement) void {
    switch (refinement) {
        .scalar, .void, .noreturn, .unimplemented => {},
        inline else => |data, t| if (data.analyte.known_value != null) {
            std.debug.panic("known_value should only exist on scalars, got {s}", .{@tagName(t)});
        },
    }
}
