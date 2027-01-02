const clr_allocator = @import("allocator.zig");
const clr = @import("clr.zig");
const debug = @import("debug.zig");
const InternPoolIndexSet = @import("InternPoolIndexSet.zig");
const compiler = @import("compiler");
const counted_loops = @import("counted_loops.zig");
const Air = compiler.Air;
const InternPool = compiler.InternPool;
const Tag = Air.Inst.Tag;
const Data = Air.Inst.Data;
const Ref = Air.Inst.Ref;
/// The compiler's `Type`, which instructions store their types as.
const AirType = @FieldType(@FieldType(Data, "ty_op"), "ty");

// =============================================================================
// Code Generation Templates
// =============================================================================
//
// Functions that generate Zig source code from AIR. Each function returns
// a heap-allocated string (via clr_allocator.allocPrint), panicking on failure.
// =============================================================================

const std = @import("std");

/// Re-export types from clr namespace for external use
pub const NameMap = clr.NameMap;
pub const FnInfo = clr.FnInfo;
pub const FieldHashMap = clr.FieldHashMap;

/// Register a name with a specific ID (typically an InternPool index).
/// Use this when you have an InternPool NullTerminatedString to ensure globally unique IDs.
fn registerNameWithId(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), id: u32, name: []const u8) void {
    const allocator = clr_allocator.allocator();

    // Check if already in map with this ID
    if (name_map.contains(id)) return;

    const duped = allocator.dupe(u8, name) catch @panic("OOM");
    name_map.put(allocator, id, duped) catch @panic("OOM");
}

/// Register a name using a hash-based ID. Use this for names without InternPool indices
/// (e.g., ZIR param names, constructed strings). Hash ensures same name = same ID across functions.
fn registerName(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), name: []const u8) u32 {
    const allocator = clr_allocator.allocator();

    // Use hash of name as ID (ensures same name = same ID globally)
    // Use upper bit to avoid collision with InternPool indices (which are typically smaller)
    const hash = std.hash.Wyhash.hash(0, name);
    const id: u32 = @truncate(hash | 0x80000000); // Set high bit to distinguish from IP indices

    // Check if already in map
    if (name_map.contains(id)) return id;

    const duped = allocator.dupe(u8, name) catch @panic("OOM");
    name_map.put(allocator, id, duped) catch @panic("OOM");
    return id;
}

/// Get the FQN for a function from its InternPool index (can be func or ptr-to-func or extern)
fn getFunctionFqn(ip: *const InternPool, idx: InternPool.Index) []const u8 {
    const key = ip.indexToKey(idx);
    switch (key) {
        .func => |f| {
            const nav = ip.getNav(f.owner_nav);
            return clr_allocator.allocator().dupe(u8, nav.fqn.toSlice(ip)) catch "";
        },
        .ptr => |ptr| {
            // Try to get function name from pointer's nav
            switch (ptr.base_addr) {
                .nav => |nav_idx| {
                    const nav = ip.getNav(nav_idx);
                    return clr_allocator.allocator().dupe(u8, nav.fqn.toSlice(ip)) catch "";
                },
                else => return "",
            }
        },
        .@"extern" => |e| {
            // Extern C functions have a name field directly - prefix with (extern)
            const name = e.name.toSlice(ip);
            return clr_allocator.allocPrint(clr_allocator.allocator(), "(extern){s}", .{name}, null);
        },
        else => return "",
    }
}

/// Register a field name mapping: {type_id, field_index} -> name_id
/// Only registers if name_id is non-zero (field has a name).
fn registerFieldName(field_map: *clr.FieldHashMap, type_id: u32, field_index: u32, name_id: u32) void {
    if (name_id == 0) return; // No name to register
    const allocator = clr_allocator.allocator();
    const key = clr.FieldKey{ .type_id = type_id, .field_index = field_index };
    field_map.put(allocator, key, name_id) catch @panic("OOM");
}

/// Returns alternative names, used for:
/// - a keyword-safe tag name using @"..." syntax to handle reserved keywords
/// - naming overloads
pub fn altName(tag: Tag) []const u8 {
    return switch (tag) {
        .@"try" => "@\"try\"",
        .struct_field_ptr_index_0, .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3 => "struct_field_ptr",
        // Zig 0.17 has a separate tag for each kind of cast that used to be a bitcast
        .bit_cast, .bit_cast_safe, .ptr_cast, .ptr_from_int, .int_from_ptr => "bitcast",
        .error_cast, .error_from_int, .int_from_error, .union_from_enum, .array_to_vector => "bitcast",
        .int_cast => "intcast",
        .int_cast_safe => "intcast_safe",
        .agg_field_val => "struct_field_val",
        .legalize_vec_elem_val => "array_elem_val",
        .legalize_vec_store_elem => "vector_store_elem",
        // Binary op variants map to base operations
        .add_safe, .add_wrap, .add_sat, .add_optimized => "add",
        .sub_safe, .sub_wrap, .sub_sat, .sub_optimized => "sub",
        .mul_safe, .mul_wrap, .mul_sat, .mul_optimized => "mul",
        .div_trunc, .div_floor, .div_ceil, .div_exact, .div_float, .div_trunc_optimized, .div_floor_optimized, .div_ceil_optimized, .div_exact_optimized, .div_float_optimized => "div",
        .rem_optimized => "rem",
        .mod_optimized => "mod",
        .shl_exact, .shl_sat => "shl",
        .shr_exact => "shr",
        .cmp_eq_optimized => "cmp_eq",
        .cmp_neq_optimized => "cmp_neq",
        .cmp_lt_optimized => "cmp_lt",
        .cmp_lte_optimized, .cmp_lte_errors_len => "cmp_lte",
        .cmp_gt_optimized => "cmp_gt",
        .cmp_gte_optimized => "cmp_gte",
        // Unary op variants map to base operations
        .neg_optimized => "neg",
        .trunc_float => "trunc",
        // Vector op variants map to base operations
        .reduce_optimized => "reduce",
        .cmp_vector_optimized => "cmp_vector",
        // Lower store_safe to store (semantically identical for analysis)
        .store_safe => "store",
        // dbg_var_val sets name on target value instruction
        .dbg_var_val => "dbg_var_val",
        else => @tagName(tag),
    };
}

/// Returns the payload string for a given tag and data.
/// Note: call tags are handled separately in buildInstLines via payloadCallParts.
fn payload(info: *const FnInfo, tag: Tag, datum: Data, arg_counter: ?*u32, inst_index: usize) []const u8 {
    return switch (tag) {
        .alloc => payloadAlloc(info, datum),
        .arg => payloadArg(info, datum, arg_counter),
        .dbg_stmt => payloadDbgStmt(info, datum),
        .store, .store_safe => payloadStore(info, datum),
        .load => payloadLoad(info, datum, inst_index),
        .ret_safe => payloadRetSafe(info, datum),
        .dbg_var_ptr, .dbg_arg_inline, .dbg_var_val => payloadDbg(info, datum),
        .bit_cast, .bit_cast_safe, .ptr_cast, .ptr_from_int, .int_from_ptr => payloadBitcast(info, datum),
        .error_cast, .error_from_int, .int_from_error, .union_from_enum, .array_to_vector => payloadBitcast(info, datum),
        .unwrap_errunion_payload, .optional_payload, .optional_payload_ptr, .unwrap_errunion_payload_ptr => payloadTransferOp(info, datum),
        .errunion_payload_ptr_set => payloadErrunionPayloadPtrSet(info, datum),
        .wrap_errunion_payload => payloadWrapErrunionPayload(info, datum),
        .wrap_optional => payloadWrapOptional(info, datum),
        .is_non_null, .is_null, .is_non_err, .is_non_null_ptr, .is_null_ptr => payloadUnOp(info, datum),
        // Additional is_* checks using un_op
        .is_err, .is_err_ptr, .is_non_err_ptr, .error_set_has_value => payloadUnOp(info, datum),
        .br => payloadBr(info, datum),
        .block => payloadBlock(info, datum),
        .struct_field_ptr_index_0 => payloadStructFieldPtr(info, datum, 0),
        .struct_field_ptr_index_1 => payloadStructFieldPtr(info, datum, 1),
        .struct_field_ptr_index_2 => payloadStructFieldPtr(info, datum, 2),
        .struct_field_ptr_index_3 => payloadStructFieldPtr(info, datum, 3),
        // Plain struct_field_ptr uses ty_pl with StructField payload (for field_index > 3)
        .struct_field_ptr => payloadStructFieldPtrGeneric(info, datum),
        .agg_field_val => payloadStructFieldVal(info, datum),
        .field_parent_ptr => payloadFieldParentPtr(info, datum),
        .ret_ptr => payloadRetPtr(info, datum),
        .ret_load => payloadRetLoad(info, datum),
        .set_union_tag => payloadSetUnionTag(info, datum),
        .get_union_tag => payloadGetUnionTag(info, datum),
        .@"try", .try_cold => payloadTry(info, datum),
        .try_ptr, .try_ptr_cold => payloadTryPtr(info, datum),
        .array_elem_val, .slice_elem_val, .legalize_vec_elem_val => payloadArrayElemVal(info, datum),
        // ptr_elem_val uses bin_op like array_elem_val
        .ptr_elem_val => payloadArrayElemVal(info, datum),
        .ptr_elem_ptr, .slice_elem_ptr => payloadPtrElemPtr(info, datum),
        .slice_ptr => payloadSlicePtr(info, datum),
        .slice => payloadSlice(info, datum),
        .array_to_slice => payloadArrayToSlice(info, datum),
        .ptr_add, .ptr_sub => payloadPtrAdd(info, datum),
        // Slice pointer access (ty_op) - creates pointer to slice component
        .ptr_slice_len_ptr, .ptr_slice_ptr_ptr => payloadSliceFieldPtr(info, datum),
        // Additional ty_op operations that transfer properties
        .optional_payload_ptr_set, .unwrap_errunion_err_ptr => payloadTransferOp(info, datum),
        // Type conversion ops (ty_op)
        .fpext, .fptrunc, .int_cast, .int_cast_safe, .addrspace_cast => payloadTransferOp(info, datum),
        .int_from_float, .int_from_float_optimized, .int_from_float_safe, .int_from_float_optimized_safe => payloadTransferOp(info, datum),
        .float_from_int => payloadTransferOp(info, datum),
        // Math unary ops (un_op) - produce scalar result
        .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10 => payloadUnOp(info, datum),
        .floor, .ceil, .round, .trunc_float, .neg, .neg_optimized, .abs => payloadUnOp(info, datum),
        // Bit operations (ty_op) - these use ty_op but UnOp expects src
        .popcount, .byte_swap, .bit_reverse, .clz => payloadTransferOp(info, datum),
        // Other ty_op operations that produce scalar (not, trunc, ctz, slice_len, etc.)
        .trunc, .ctz, .slice_len, .unwrap_errunion_err => payloadTransferOp(info, datum),
        .not => payloadNot(info, datum),
        // is_named_enum_value uses un_op
        .is_named_enum_value => payloadUnOp(info, datum),
        // Vector ops
        .splat => payloadTransferOp(info, datum),
        // C varargs (ty_op)
        .c_va_arg, .c_va_copy => payloadTransferOp(info, datum),
        // Binary arithmetic (bin_op)
        // Unlike the variants that wrap or saturate, these have the mathematical result
        .add, .sub, .add_safe, .sub_safe => payloadExactBinOp(info, datum),
        .mul, .div_trunc, .div_floor, .div_ceil, .div_exact, .rem, .mod => payloadBinOp(info, datum),
        .min, .max => payloadBinOp(info, datum),
        .bit_and, .bit_or, .xor => payloadBinOp(info, datum),
        .shl, .shr => payloadBinOp(info, datum),
        .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte => payloadBinOp(info, datum),
        // Safe/wrap/sat variants (bin_op)
        .add_wrap, .add_sat, .sub_wrap, .sub_sat => payloadBinOp(info, datum),
        .mul_safe, .mul_wrap, .mul_sat => payloadBinOp(info, datum),
        .div_float, .shr_exact, .shl_exact, .shl_sat => payloadBinOp(info, datum),
        // Optimized variants (bin_op)
        .add_optimized, .sub_optimized, .mul_optimized => payloadBinOp(info, datum),
        .div_float_optimized, .div_trunc_optimized, .div_floor_optimized, .div_ceil_optimized, .div_exact_optimized => payloadBinOp(info, datum),
        .rem_optimized, .mod_optimized => payloadBinOp(info, datum),
        .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized => payloadBinOp(info, datum),
        .cmp_gte_optimized, .cmp_gt_optimized, .cmp_neq_optimized => payloadBinOp(info, datum),
        .cmp_lte_errors_len => payloadCmpErrorsLen(info, datum),
        .loop => ".{}", // Loop uses Block payload, but tag handler doesn't need it
        .repeat => payloadRepeat(info, datum),
        .switch_dispatch => payloadSwitchDispatch(info, datum),
        // Void/noreturn tags - no payload needed
        .ret, .trap, .breakpoint, .unreach => ".{}",
        .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release, .atomic_store_seq_cst => ".{}",
        .memset, .memset_safe => payloadMemset(info, datum),
        .memcpy => payloadMemcpy(info, datum),
        .memmove => payloadMemmove(info, datum),
        .prefetch, .set_err_return_trace, .save_err_return_trace_index => ".{}",
        .legalize_vec_store_elem => ".{}",
        .c_va_end => ".{}",
        // Error trace (ty field only)
        .err_return_trace, .c_va_start => ".{}",
        // Frame/runtime addresses
        .frame_addr, .ret_addr => ".{}",
        // Runtime nav pointer
        .runtime_nav_ptr => ".{}",
        // Inferred allocs
        .inferred_alloc, .inferred_alloc_comptime => ".{}",
        // Atomic ops - complex payloads, stub for now
        .atomic_load, .atomic_rmw => ".{}",
        .cmpxchg_weak, .cmpxchg_strong => ".{}",
        // Shuffle ops (ty_pl)
        .shuffle_one, .shuffle_two => ".{}",
        // Reduce ops
        .reduce, .reduce_optimized => payloadReduce(info, datum),
        // WASM ops
        .wasm_memory_grow, .wasm_memory_size => ".{}",
        .work_group_id, .work_group_size, .work_item_id => ".{}",
        // Mul add (pl_op)
        .mul_add => ".{}",
        // Assembly
        .assembly => ".{}",
        // Tag/error name
        .tag_name, .error_name => ".{}",
        // Cmp vector (ty_pl with VectorCmp payload)
        .cmp_vector, .cmp_vector_optimized => payloadCmpVector(info, datum),
        // Select (pl_op with Bin payload)
        .select => payloadSelect(info, datum),
        // Overflow ops (ty_pl with Bin payload)
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow => payloadOverflowOp(info, datum),
        .aggregate_init => payloadAggregateInit(info, datum),
        .union_init => payloadUnionInit(info, datum),
        else => ".{}",
    };
}

/// Payload for binary operations using bin_op field
fn payloadBinOp(info: *const FnInfo, datum: Data) []const u8 {
    const lhs_str = srcString(info, datum.bin_op.lhs);
    const rhs_str = srcString(info, datum.bin_op.rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .lhs = {s}, .rhs = {s} }}", .{ lhs_str, rhs_str }, null);
}

/// Payload for cmp_vector. The extra data is a `VectorCmp`: both operands, then the operator, which doesn't matter.
fn payloadCmpVector(info: *const FnInfo, datum: Data) []const u8 {
    const payload_index = datum.ty_pl.payload;
    const lhs_str = srcString(info, @enumFromInt(info.extra[payload_index]));
    const rhs_str = srcString(info, @enumFromInt(info.extra[payload_index + 1]));
    return clr_allocator.allocPrint(info.arena, ".{{ .lhs = {s}, .rhs = {s} }}", .{ lhs_str, rhs_str }, null);
}

fn payloadExactBinOp(info: *const FnInfo, datum: Data) []const u8 {
    const lhs_str = srcString(info, datum.bin_op.lhs);
    const rhs_str = srcString(info, datum.bin_op.rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .lhs = {s}, .rhs = {s}, .is_exact = true }}", .{ lhs_str, rhs_str }, null);
}

/// Payload for not (ty_op), which negates a boolean or the bits of an integer
fn payloadNot(info: *const FnInfo, datum: Data) []const u8 {
    const src_str = srcString(info, datum.ty_op.operand);
    const is_bool = datum.ty_op.ty.toIntern() == .bool_type;
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}{s} }}", .{ src_str, if (is_bool) ", .is_bool = true" else "" }, null);
}

/// Payload for cmp_lte_errors_len (un_op: integer), which compares its operand with the number of
/// errors in the program. That number is always defined, so any defined scalar can stand in for it.
fn payloadCmpErrorsLen(info: *const FnInfo, datum: Data) []const u8 {
    const lhs_str = srcString(info, datum.un_op);
    return clr_allocator.allocPrint(info.arena, ".{{ .lhs = {s}, .rhs = .{{ .interned = .{{ .ip_idx = 0, .ty = .{{ .scalar = .{{}} }} }} }} }}", .{lhs_str}, null);
}

/// Payload for memset/memset_safe (bin_op: dest slice, value)
fn payloadMemset(info: *const FnInfo, datum: Data) []const u8 {
    const dest_str = srcString(info, datum.bin_op.lhs);
    const value_str = srcString(info, datum.bin_op.rhs);
    const undef_str = if (isUndefRef(info.ip, datum.bin_op.rhs)) ", .is_undef = true" else "";
    return clr_allocator.allocPrint(info.arena, ".{{ .dest = {s}, .value = {s}{s} }}", .{ dest_str, value_str, undef_str }, null);
}

/// Payload for memcpy (bin_op: dest slice, src pointer) - noalias: src and dest cannot overlap
fn payloadMemcpy(info: *const FnInfo, datum: Data) []const u8 {
    const dest_str = srcString(info, datum.bin_op.lhs);
    const src_str = srcString(info, datum.bin_op.rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .dest = {s}, .src = {s} }}", .{ dest_str, src_str }, null);
}

/// Payload for memmove (bin_op: dest slice, src pointer) - src and dest may overlap
fn payloadMemmove(info: *const FnInfo, datum: Data) []const u8 {
    const dest_str = srcString(info, datum.bin_op.lhs);
    const src_str = srcString(info, datum.bin_op.rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .dest = {s}, .src = {s} }}", .{ dest_str, src_str }, null);
}

/// Payload for reduce (reduce: operand)
fn payloadReduce(info: *const FnInfo, datum: Data) []const u8 {
    const src_str = srcString(info, datum.reduce.operand);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{src_str}, null);
}

/// Payload for select (pl_op with Bin payload: mask is operand, a/b from extra)
fn payloadSelect(info: *const FnInfo, datum: Data) []const u8 {
    const mask_str = srcString(info, datum.pl_op.operand);
    // Extract a and b from extra data (Bin payload)
    const payload_index = datum.pl_op.payload;
    const a_raw = info.extra[payload_index];
    const b_raw = info.extra[payload_index + 1];
    const a: Ref = @enumFromInt(a_raw);
    const b: Ref = @enumFromInt(b_raw);
    const a_str = srcString(info, a);
    const b_str = srcString(info, b);
    return clr_allocator.allocPrint(info.arena, ".{{ .mask = {s}, .a = {s}, .b = {s} }}", .{ mask_str, a_str, b_str }, null);
}

/// Payload for overflow ops (ty_pl with Bin payload)
fn payloadOverflowOp(info: *const FnInfo, datum: Data) []const u8 {
    // Extract lhs and rhs from extra data (Bin payload)
    const payload_index = datum.ty_pl.payload;
    const lhs_raw = info.extra[payload_index];
    const rhs_raw = info.extra[payload_index + 1];
    const lhs: Ref = @enumFromInt(lhs_raw);
    const rhs: Ref = @enumFromInt(rhs_raw);
    const lhs_str = srcString(info, lhs);
    const rhs_str = srcString(info, rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .lhs = {s}, .rhs = {s}{s} }}", .{ lhs_str, rhs_str, overflowTypeString(info, datum) }, null);
}

/// The type of the operands. The result is a tuple of that and the overflow bit.
fn overflowTypeString(info: *const FnInfo, datum: Data) []const u8 {
    const zcu = info.zcu orelse return ""; // unit tests have no types
    const result = info.ip.indexToKey(datum.ty_pl.ty.toIntern());
    const ty = result.tuple_type.types.get(info.ip)[0];
    return intTypeString(info, zcu, ty);
}

/// The `int` of a tag if `ty` is an integer type.
fn intTypeString(info: *const FnInfo, zcu: *const compiler.Zcu, ty: InternPool.Index) []const u8 {
    if (!info.ip.isIntegerType(ty)) return ""; // e.g. a vector
    const int = AirType.fromInterned(ty).intInfo(zcu);
    return clr_allocator.allocPrint(info.arena, ", .int = .{{ .is_signed = {}, .bits = {d} }}", .{ int.signedness == .signed, int.bits }, null);
}

/// Payload for plain struct_field_ptr (field_index > 3, uses ty_pl with StructField)
fn payloadStructFieldPtrGeneric(info: *const FnInfo, datum: Data) []const u8 {
    const ty_str = instTypeString(info, datum.ty_pl.ty);

    // Extract from extra data (StructField payload has two u32 fields)
    const payload_index = datum.ty_pl.payload;
    // StructField: struct_operand (Ref as u32), field_index (u32)
    const operand_raw = info.extra[payload_index];
    const field_index = info.extra[payload_index + 1];
    const operand: Ref = @enumFromInt(operand_raw);
    const base_src = srcString(info, operand);

    // Extract container type_id from operand's type and check if packed
    var type_id: u32 = 0;
    var is_packed: bool = false;

    const operand_type: ?InternPool.Index = if (operand.toIndex()) |idx|
        getInstResultType(info.ip, info.tags, info.data, @intFromEnum(idx))
    else if (operand.toInterned()) |interned_idx|
        info.ip.typeOf(interned_idx)
    else
        null;

    if (operand_type) |ptr_type_idx| {
        const ptr_key = info.ip.indexToKey(ptr_type_idx);
        if (ptr_key == .ptr_type) {
            const child_idx = ptr_key.ptr_type.child;
            type_id = @intFromEnum(child_idx);
            // Check if the container is a packed struct
            const child_key = info.ip.indexToKey(child_idx);
            if (child_key == .struct_type) {
                const loaded = info.ip.loadStructType(child_idx);
                is_packed = loaded.layout == .@"packed";
            }
        }
    }

    if (is_packed) {
        return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .field_index = {d}, .ty = {s}, .type_id = {d}, .is_packed = true }}", .{ base_src, field_index, ty_str, type_id }, null);
    } else {
        return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .field_index = {d}, .ty = {s}, .type_id = {d} }}", .{ base_src, field_index, ty_str, type_id }, null);
    }
}

/// The type stored in an instruction, as a Type string.
fn instTypeString(info: *const FnInfo, ty: AirType) []const u8 {
    // Reads the field instead of calling toIntern, because unit tests leave out types they don't need.
    return typeToString(info.name_map, info.field_map, info.arena, info.ip, ty.ip_index);
}

/// Payload for operations that transfer all properties from source to result.
/// Used for unwrap_errunion_payload, optional_payload, etc. where the result carries
/// the same memory safety / allocation state as the source.
fn payloadTransferOp(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    const src_str = srcString(info, operand);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{src_str}, null);
}

/// Payload for ptr_slice_ptr_ptr and ptr_slice_len_ptr.
/// These create pointers to slice components, so we need the result type.
fn payloadSliceFieldPtr(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    const src_str = srcString(info, operand);
    const ty_str = instTypeString(info, datum.ty_op.ty);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}, .ty = {s} }}", .{ src_str, ty_str }, null);
}

/// Payload for union_init (ty_pl: field_index and init ref in extra)
fn payloadUnionInit(info: *const FnInfo, datum: Data) []const u8 {
    // Read the raw bytes, since accessing the extern union can crash in the plugin
    const raw_ptr: [*]const u32 = @ptrCast(&datum);
    const payload_index = raw_ptr[1];
    const field_index = info.extra[payload_index];
    const init_ref: Ref = @enumFromInt(info.extra[payload_index + 1]);
    return clr_allocator.allocPrint(info.arena, ".{{ .field_index = {d}, .init = {s}, .ty = {s}, .type_id = {d} }}", .{
        field_index,
        srcString(info, init_ref),
        instTypeString(info, datum.ty_pl.ty),
        @intFromEnum(datum.ty_pl.ty.ip_index),
    }, null);
}

/// Payload for wrap_errunion_payload - wraps a value in an error union (success case).
/// Takes a payload value and creates an error union containing that value.
fn payloadWrapErrunionPayload(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    const src_str = srcString(info, operand);
    const ty_str = instTypeString(info, datum.ty_op.ty);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}, .ty = {s} }}", .{ src_str, ty_str }, null);
}

/// Payload for wrap_optional - wraps a value in an optional (non-null case).
/// Takes a payload value and creates an optional containing that value.
/// Whether a cast turns a pointer that can't be null into an optional. The compiler uses the same
/// cast for pointers that can be null, e.g. C pointers. Those stay a bitcast, and so does everything
/// whose type isn't known here.
fn wrapsNonNullPointer(info: *const FnInfo, datum: Data) bool {
    const result_type_index = datum.ty_op.ty.ip_index;
    if (isWellKnownType(result_type_index)) return false; // none of them is an optional pointer
    const result_type = info.ip.indexToKey(result_type_index);
    if (result_type != .opt_type or !isNonNullPointer(info.ip, result_type.opt_type)) return false;
    // Constants already have the type of the result
    const operand = datum.ty_op.operand.toIndex() orelse return false;
    const operand_type = operandType(info, @intFromEnum(operand)) orelse return false;
    return isNonNullPointer(info.ip, operand_type);
}

/// Function pointers aren't included, they are tracked as functions.
fn isNonNullPointer(ip: *const InternPool, ty: InternPool.Index) bool {
    const key = ip.indexToKey(ty);
    if (key != .ptr_type) return false;
    const pointer = key.ptr_type;
    if (pointer.flags.size == .c or pointer.flags.is_allowzero) return false;
    return ip.indexToKey(pointer.child) != .func_type;
}

/// The type of an instruction that can produce a pointer. Null for others.
fn operandType(info: *const FnInfo, inst: usize) ?InternPool.Index {
    if (getInstResultType(info.ip, info.tags, info.data, inst)) |ty| return ty;
    if (inst >= info.tags.len or inst >= info.data.len) return null;
    const datum = info.data[inst];
    return switch (info.tags[inst]) {
        .arg => datum.arg.ty.toIntern(),
        .ret_ptr => datum.ty.toIntern(),
        .unwrap_errunion_payload, .optional_payload, .slice_ptr, .array_to_slice => datum.ty_op.ty.toIntern(),
        .struct_field_ptr, .agg_field_val, .field_parent_ptr, .ptr_elem_ptr, .slice_elem_ptr, .ptr_add, .ptr_sub => datum.ty_pl.ty.toIntern(),
        .call, .call_always_tail, .call_never_tail, .call_never_inline => {
            const callee = datum.pl_op.operand.toInterned() orelse return null; // called through a pointer
            var callee_type = info.ip.indexToKey(info.ip.typeOf(callee));
            if (callee_type == .ptr_type) callee_type = info.ip.indexToKey(callee_type.ptr_type.child);
            return if (callee_type == .func_type) callee_type.func_type.return_type else null;
        },
        else => null,
    };
}

fn payloadWrapOptional(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    const src_str = srcString(info, operand);
    const ty_str = instTypeString(info, datum.ty_op.ty);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}, .ty = {s} }}", .{ src_str, ty_str }, null);
}

/// Payload for errunion_payload_ptr_set - gets pointer to error union payload.
/// Takes pointer to error union *(E!T) and returns pointer to payload *T.
fn payloadErrunionPayloadPtrSet(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    // operand is the pointer to the error union
    if (operand.toIndex()) |idx| {
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {d} }}", .{@intFromEnum(idx)}, null);
    }
    // Interned/other case - shouldn't happen for pointer operations
    return ".{ .ptr = null }";
}

/// Payload for .try/.try_cold - extracts success payload from error union.
/// Uses pl_op.operand to get the error union source.
fn payloadTry(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.pl_op.operand;
    const src_str = srcString(info, operand);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{src_str}, null);
}

/// Payload for .try_ptr/.try_ptr_cold (ty_pl: the pointer is the first field of TryPtr in extra).
fn payloadTryPtr(info: *const FnInfo, datum: Data) []const u8 {
    const raw_ptr: [*]const u32 = @ptrCast(&datum);
    const ptr_ref: Ref = @enumFromInt(info.extra[raw_ptr[1]]);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{srcString(info, ptr_ref)}, null);
}

/// Payload for bitcast - includes destination type for analysis.
fn payloadBitcast(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.ty_op.operand;
    const src_str = srcString(info, operand);

    const ty_str = instTypeString(info, datum.ty_op.ty);
    const int_str = if (info.zcu) |zcu| intTypeString(info, zcu, datum.ty_op.ty.toIntern()) else ""; // unit tests have no types
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}, .ty = {s}{s} }}", .{ src_str, ty_str, int_str }, null);
}

/// Payload for un_op instructions (is_non_null, is_null, etc.) that use datum.un_op
fn payloadUnOp(info: *const FnInfo, datum: Data) []const u8 {
    const src_str = srcString(info, datum.un_op);
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{src_str}, null);
}

/// Payload for array_elem_val - gets a value from an array/region at an index.
/// bin_op: lhs = array/region, rhs = index
fn payloadArrayElemVal(info: *const FnInfo, datum: Data) []const u8 {
    // lhs is the array/region source
    const base_str = srcString(info, datum.bin_op.lhs);
    return elementPayload(info, base_str, datum.bin_op.rhs);
}

fn elementPayload(info: *const FnInfo, base_str: []const u8, index_ref: Ref) []const u8 {
    if (constantIndex(info, index_ref)) |i| {
        return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .index = .{{ .constant = {d} }} }}", .{ base_str, i }, null);
    }
    if (info.counted.counterOf(info.tags, info.data, index_ref)) |counter| switch (counter) {
        .constant => |i| return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .index = .{{ .constant = {d} }} }}", .{ base_str, i }, null),
        .run_of => |loop| return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .index = .{{ .sweep = {d} }} }}", .{ base_str, loop }, null),
    };
    return clr_allocator.allocPrint(info.arena, ".{{ .base = {s} }}", .{base_str}, null);
}

fn constantIndex(info: *const FnInfo, ref: Ref) ?u64 {
    return constantInt(info.ip, ref.toInterned() orelse return null);
}

fn constantInt(ip: *const InternPool, index: InternPool.Index) ?u64 {
    const key = ip.indexToKey(index);
    if (key != .int) return null; // e.g. undefined
    return switch (key.int.storage) {
        .u64 => |value| value,
        .i64 => |value| std.math.cast(u64, value),
        .big_int => null, // too large for an index
    };
}

/// Payload for ptr_elem_ptr - gets a pointer to an array/region element.
/// ty_pl with Bin payload: lhs = pointer to array/region, rhs = index
fn payloadPtrElemPtr(info: *const FnInfo, datum: Data) []const u8 {
    const payload_index = datum.ty_pl.payload;
    // Bin: lhs (Ref as u32), rhs (Ref as u32)
    const lhs_raw = info.extra[payload_index];
    const lhs_ref: Ref = @enumFromInt(lhs_raw);
    const base_str = srcString(info, lhs_ref);
    return elementPayload(info, base_str, @enumFromInt(info.extra[payload_index + 1]));
}

/// The loops whose counter is used as the index of an array that is tracked element by element.
/// Running the others exactly would only cost time.
fn findCountedLoops(info: *const FnInfo) counted_loops.Result {
    var accesses: std.ArrayListUnmanaged(struct { base: Ref, index: Ref }) = .empty;
    for (info.tags, info.data) |tag, datum| {
        const base, const index = elementAccess(info, tag, datum) orelse continue; // does something else
        if (index.toIndex() == null or !holdsPointers(info, base)) continue;
        accesses.append(info.arena, .{ .base = base, .index = index }) catch @panic("out of memory");
    }
    // Without types nothing is known about arrays. Only unit tests have none.
    if (accesses.items.len == 0 and (info.zcu == null or std.mem.indexOfScalar(Tag, info.tags, .loop) == null)) return .{};

    const Constants = struct {
        info: *const FnInfo,

        pub fn get(self: @This(), ref: Ref) ?u64 {
            return constantIndex(self.info, ref);
        }
    };
    const found = counted_loops.find(info.arena, Constants{ .info = info }, info.tags, info.data, info.extra);
    var result: counted_loops.Result = .{ .filling = if (info.zcu == null) &.{} else FillingLoops.find(info, found) };
    if (accesses.items.len == 0) return result;
    for (found.loops.items) |counted| {
        const is_used = for (accesses.items) |access| {
            const counter = found.counterOf(info.tags, info.data, access.index) orelse continue; // not a counter
            if (counter != .run_of or counter.run_of != counted.loop) continue;
            // A longer loop is only run if it covers a whole array, see `Inst.sampled_loop`
            if (!isLong(counted) or arrayLength(info, access.base) == counted.runs.constant) break true;
        } else false;
        if (is_used) result.loops.append(info.arena, counted) catch @panic("out of memory");
    }
    // Without its loop being counted, the run isn't known either
    var it = found.counters.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* == .run_of and result.byLoop(entry.value_ptr.run_of) == null) continue;
        result.counters.put(info.arena, entry.key_ptr.*, entry.value_ptr.*) catch @panic("out of memory");
    }
    return result;
}

/// Finds the blocks that a jump can leave while there is still code in them to run. `ending` are the blocks that
/// end where `body` does. Loops collect the paths that leave them or end a counted run themselves.
fn findOpenBlocks(info: *FnInfo, body: []const u32, ending: []const u32) void {
    for (body, 0..) |idx, i| {
        const outer: []const u32 = if (i + 1 == body.len) ending else &.{};
        switch (info.tags[idx]) {
            .br => {
                const target: u32 = @intFromEnum(info.data[idx].br.block_inst);
                if (std.mem.indexOfScalar(u32, ending, target) != null) continue; // skips nothing
                if (target + 1 < info.tags.len and info.tags[target + 1] == .loop) continue;
                const ends_run = for (info.counted.loops.items) |counted| {
                    if (counted.block == target) break true;
                } else false;
                if (!ends_run) info.open_blocks.put(info.arena, target, {}) catch @panic("out of memory");
            },
            .block, .dbg_inline_block => if (inlinedBody(info, idx)) |inner| {
                const with_block = std.mem.concat(info.arena, u32, &.{ outer, &.{idx} }) catch @panic("out of memory");
                findOpenBlocks(info, inner, with_block);
            },
            .loop => if (extractBlockBody(idx, info.data, info.extra)) |inner| findOpenBlocks(info, inner, &.{}),
            .cond_br => if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                findOpenBlocks(info, bodies.then, outer);
                findOpenBlocks(info, bodies.@"else", outer);
            },
            .switch_br, .loop_switch_br => if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                const after = if (info.tags[idx] == .switch_br) outer else &.{}; // another case can follow
                for (bodies.cases) |case| findOpenBlocks(info, case.body, after);
                findOpenBlocks(info, bodies.else_body, after);
            },
            else => {}, // has no body, or one that always returns
        }
    }
}

/// Finds the loops that are known to run at least once, and in which every write to an array sets all of it.
/// The elements of most arrays share one state, so for the others the code after the loop has to
/// allow that it didn't run.
const FillingLoops = struct {
    info: *const FnInfo,
    found: counted_loops.Result,
    loops: std.ArrayListUnmanaged(counted_loops.CountedLoop) = .empty,
    /// The arguments that `isWhole` relies on, as instructions
    args: *Set,

    const Set = std.AutoHashMapUnmanaged(u32, void);

    fn find(info: *const FnInfo, found: counted_loops.Result) []const counted_loops.CountedLoop {
        var args: Set = .empty;
        var self: FillingLoops = .{ .info = info, .found = found, .args = &args };
        for (found.loops.items) |counted| {
            if (counted.runs == .constant and exitOf(info, counted) != null and self.goesOverArray(counted)) self.loops.append(info.arena, counted) catch @panic("out of memory");
        }
        // A loop can depend on the ones around it and in it
        var i: usize = 0;
        while (i < self.loops.items.len) {
            if (self.fillsArrays(self.loops.items[i])) {
                i += 1;
                continue;
            }
            _ = self.loops.swapRemove(i);
            i = 0;
        }
        for (self.loops.items) |*counted| {
            if (!self.fillsArrays(counted.*)) unreachable; // checked above
            counted.args = self.argNumbers();
        }
        return self.loops.items;
    }

    /// Whether the counter is the index of an array with as many elements as there are runs. After other loops,
    /// a variable that is only set in the loop still counts as maybe undefined.
    fn goesOverArray(self: *const FillingLoops, counted: counted_loops.CountedLoop) bool {
        const info = self.info;
        for (info.tags, info.data) |tag, datum| {
            if (tag != .ptr_elem_ptr) continue;
            const base, const index = elementAccess(info, tag, datum).?; // it is one
            const counter = self.found.counterOf(info.tags, info.data, index) orelse continue; // any index
            if (counter == .run_of and counter.run_of == counted.loop and arrayLength(info, base) == counted.runs.constant) return true;
        }
        return false;
    }

    /// The numbers of the arguments in `args`, e.g. "0, 2".
    fn argNumbers(self: *const FillingLoops) []const u8 {
        var list: []const u8 = "";
        var number: u32 = 0;
        for (self.info.tags, 0..) |tag, i| {
            if (tag != .arg) continue;
            defer number += 1;
            if (!self.args.contains(@intCast(i))) continue;
            list = clr_allocator.allocPrint(self.info.arena, "{s}{s}{d}", .{ list, if (list.len == 0) "" else ", ", number }, null);
        }
        return list;
    }

    /// The line that tells a call which of its arguments point to a whole variable. Empty if none do.
    fn passWholeLine(info: *const FnInfo, datum: Data) []const u8 {
        if (info.zcu == null) return ""; // unit tests have no types
        var args: Set = .empty;
        const self: FillingLoops = .{ .info = info, .found = .{}, .args = &args };
        var list: []const u8 = "";
        var number: u32 = 0;
        const start = datum.pl_op.payload;
        for (info.extra[start + 1 ..][0..info.extra[start]]) |raw| {
            const arg: Ref = @enumFromInt(raw);
            if (arg.toInterned()) |value| if (isZeroSizedType(info.ip, info.ip.typeOf(value))) continue; // isn't passed
            defer number += 1;
            if (number >= 32) break; // `Context.max_whole_args`
            const inst: u32 = @intFromEnum(arg.toIndex() orelse continue); // a constant or a global
            const child = pointee(info, operandType(info, inst) orelse continue) orelse continue; // no pointer to one thing
            if (isPlain(info, child)) continue; // holds no array
            args.clearRetainingCapacity();
            if (!self.isWhole(arg)) continue;
            list = clr_allocator.allocPrint(info.arena, "{s}{s}.{{ .arg = {d}, .if_whole = &.{{ {s} }} }}", .{ list, if (list.len == 0) "" else ", ", number, self.argNumbers() }, null);
        }
        if (list.len == 0) return "";
        return clr_allocator.allocPrint(info.arena, "    Inst.passWhole(state, &.{{ {s} }});\n", .{list}, null);
    }

    /// The `br` that leaves the loop when its condition is false. Null if the exit does something else, e.g. returns.
    fn exitOf(info: *const FnInfo, counted: counted_loops.CountedLoop) ?u32 {
        const bodies = extractCondBrBodies(counted.cond_br, info.data, info.extra) orelse return null;
        if (bodies.@"else".len == 0) return null;
        const last = bodies.@"else"[bodies.@"else".len - 1];
        if (info.tags[last] != .br) return null;
        return if (@intFromEnum(info.data[last].br.block_inst) + 1 == counted.loop) last else null;
    }

    /// Afterwards, `args` are the arguments that have to point to a whole variable.
    fn fillsArrays(self: *const FillingLoops, counted: counted_loops.CountedLoop) bool {
        const info = self.info;
        self.args.clearRetainingCapacity();
        var can_fail = false;
        const body = extractBlockBody(counted.loop, info.data, info.extra) orelse return false;
        if (skipsCode(info, body, &.{}) or isSkipped(info, info.extra[info.extra[0] + 1 ..][0..info.extra[info.extra[0]]], counted.loop, &.{})) return false;
        const inside: NullChecks = .init(info, body);
        const exit = exitOf(info, counted).?; // checked by `find`
        var it = inside.all.keyIterator();
        while (it.next()) |idx| {
            const datum = info.data[idx.*];
            switch (info.tags[idx.*]) {
                .store, .store_safe => if (!self.isWhole(datum.bin_op.lhs)) return false,
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                    if (isDebugCall(info.ip, datum)) continue; // isn't analyzed
                    const args_start = datum.pl_op.payload;
                    for (info.extra[args_start + 1 ..][0..info.extra[args_start]]) |arg| {
                        if (!self.isKept(@enumFromInt(arg))) return false;
                    }
                },
                // After an early end, only some elements are set
                .br => if (idx.* != exit and !inside.all.contains(@intFromEnum(datum.br.block_inst))) return false,
                .ret, .ret_safe, .ret_load => return false,
                // Can write a part of an array
                .memset, .memset_safe, .memcpy, .memmove, .assembly, .legalize_vec_store_elem => return false,
                .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release, .atomic_store_seq_cst => return false,
                .atomic_rmw, .cmpxchg_weak, .cmpxchg_strong => return false,
                // Nothing in this function uses its variables after it returned an error
                .@"try", .try_cold => if (self.returnsError(datum)) {
                    can_fail = true;
                } else return false,
                .try_ptr, .try_ptr_cold => return false, // not looked into
                else => {}, // writes no array
            }
        }
        // The caller can go on with an array that is only partly set
        return !can_fail or self.args.count() == 0;
    }

    /// Whether the function returns if this `try` gets an error. In an inline function, it jumps instead.
    fn returnsError(self: *const FillingLoops, datum: Data) bool {
        const info = self.info;
        const start = datum.pl_op.payload;
        const body = info.extra[start + 1 ..][0..info.extra[start]];
        const inside: NullChecks = .init(info, body);
        var it = inside.all.keyIterator();
        while (it.next()) |idx| switch (info.tags[idx.*]) {
            .br => if (!inside.all.contains(@intFromEnum(info.data[idx.*].br.block_inst))) return false,
            .repeat, .switch_dispatch, .@"try", .try_cold, .try_ptr, .try_ptr_cold => return false, // not looked into
            else => {}, // stays in the body, or ends the function
        };
        return true;
    }

    /// Whether a jump in this body can skip code, e.g. `continue`. CLR forgets the state of such a path,
    /// unless it leaves a loop. `ending` are the blocks that end where this body does.
    fn skipsCode(info: *const FnInfo, body: []const u32, ending: []const u32) bool {
        for (body, 0..) |idx, i| {
            const outer: []const u32 = if (i + 1 == body.len) ending else &.{};
            switch (info.tags[idx]) {
                .br => {
                    const target: u32 = @intFromEnum(info.data[idx].br.block_inst);
                    if (std.mem.indexOfScalar(u32, ending, target) != null) continue;
                    if (target + 1 < info.tags.len and info.tags[target + 1] == .loop) continue; // leaves the loop
                    return true;
                },
                .block, .dbg_inline_block => if (inlinedBody(info, idx)) |inner| {
                    const with_block = std.mem.concat(info.arena, u32, &.{ outer, &.{idx} }) catch @panic("out of memory");
                    if (skipsCode(info, inner, with_block)) return true;
                },
                // Another run can follow, so nothing ends where the body does
                .loop => if (extractBlockBody(idx, info.data, info.extra)) |inner| if (skipsCode(info, inner, &.{})) return true,
                .cond_br => if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                    if (skipsCode(info, bodies.then, outer) or skipsCode(info, bodies.@"else", outer)) return true;
                },
                .switch_br => if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                    for (bodies.cases) |case| if (skipsCode(info, case.body, outer)) return true;
                    if (skipsCode(info, bodies.else_body, outer)) return true;
                },
                .loop_switch_br => return true, // not looked into
                else => {}, // has no body, or `fillsArrays` rejects it
            }
        }
        return false;
    }

    /// Whether a jump before the loop can skip it, e.g. in a block that `break` leaves. `around` are the
    /// blocks around `body`.
    fn isSkipped(info: *const FnInfo, body: []const u32, loop: u32, around: []const u32) bool {
        for (body, 0..) |idx, i| {
            if (idx == loop) return jumpsTo(info, body[0..i], around);
            const with_block = std.mem.concat(info.arena, u32, &.{ around, &.{idx} }) catch @panic("out of memory");
            for (bodiesOf(info, idx)) |inner| {
                if (!NullChecks.init(info, inner).all.contains(loop)) continue;
                return jumpsTo(info, body[0..i], around) or isSkipped(info, inner, loop, with_block);
            }
        }
        return true; // in a body that isn't looked into, so nothing is known
    }

    fn jumpsTo(info: *const FnInfo, body: []const u32, targets: []const u32) bool {
        const inside: NullChecks = .init(info, body);
        var it = inside.all.keyIterator();
        while (it.next()) |idx| {
            if (info.tags[idx.*] != .br) continue;
            const target: u32 = @intFromEnum(info.data[idx.*].br.block_inst);
            if (target + 1 < info.tags.len and info.tags[target + 1] == .loop) continue; // CLR keeps the state
            if (std.mem.indexOfScalar(u32, targets, target) != null) return true;
        }
        return false;
    }

    fn bodiesOf(info: *const FnInfo, idx: u32) []const []const u32 {
        var bodies: std.ArrayListUnmanaged([]const u32) = .empty;
        switch (info.tags[idx]) {
            .block, .dbg_inline_block => if (inlinedBody(info, idx)) |inner| bodies.append(info.arena, inner) catch @panic("out of memory"),
            .loop => if (extractBlockBody(idx, info.data, info.extra)) |inner| bodies.append(info.arena, inner) catch @panic("out of memory"),
            .cond_br => if (extractCondBrBodies(idx, info.data, info.extra)) |both| bodies.appendSlice(info.arena, &.{ both.then, both.@"else" }) catch @panic("out of memory"),
            .switch_br, .loop_switch_br => if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |all| {
                for (all.cases) |case| bodies.append(info.arena, case.body) catch @panic("out of memory");
                bodies.append(info.arena, all.else_body) catch @panic("out of memory");
            },
            else => {}, // has none, or `isSkipped` rejects a loop in it
        }
        return bodies.items;
    }

    /// The argument that a constant holds. Zig copies an argument to one before using its fields.
    fn copiedArg(info: *const FnInfo, load: u32) ?u32 {
        var variable: u32 = @intFromEnum(info.data[load].ty_op.operand.toIndex() orelse return null);
        if (info.tags[variable] == .ptr_cast) variable = @intFromEnum(info.data[variable].ty_op.operand.toIndex() orelse return null);
        if (info.tags[variable] != .alloc) return null;
        const ref = @as(Air.Inst.Index, @enumFromInt(variable)).toRef();
        if (counted_loops.isUsedInExtra(info.tags, info.data, info.extra, ref)) return null;
        var arg: ?u32 = null;
        for (info.tags, info.data) |tag, datum| {
            if (!counted_loops.isUsedInData(tag, &datum, ref)) continue;
            switch (tag) {
                .load, .dbg_var_ptr => {},
                .store, .store_safe => {
                    if (arg != null or datum.bin_op.lhs != ref) return null;
                    arg = @intFromEnum(datum.bin_op.rhs.toIndex() orelse return null);
                },
                .ptr_cast => {
                    const key = info.ip.indexToKey(datum.ty_op.ty.toIntern());
                    if (key != .ptr_type or !key.ptr_type.flags.is_const) return null;
                },
                else => return null, // can change it
            }
        }
        const found = arg orelse return null;
        return if (info.tags[found] == .arg) found else null;
    }

    /// Whether what a pointer refers to is no part of an array, or the loops set every such part.
    fn isWhole(self: *const FillingLoops, pointer: Ref) bool {
        const info = self.info;
        const inst: u32 = @intFromEnum(pointer.toIndex() orelse return false); // can point into a global array
        const datum = info.data[inst];
        return switch (info.tags[inst]) {
            .alloc, .ret_ptr => true,
            // A pointer to a number can point to one element
            .arg => blk: {
                const child = pointee(info, datum.arg.ty.toIntern()) orelse break :blk false; // a slice, or no pointer
                if (isPlain(info, child)) break :blk false;
                self.args.put(info.arena, inst, {}) catch @panic("out of memory");
                break :blk true;
            },
            .load => if (copiedArg(info, inst)) |arg| self.isWhole(@as(Air.Inst.Index, @enumFromInt(arg)).toRef()) else false,
            .struct_field_ptr => self.isWhole(@enumFromInt(info.extra[datum.ty_pl.payload])),
            .struct_field_ptr_index_0, .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3 => self.isWhole(datum.ty_op.operand),
            .ptr_cast => blk: {
                const child = pointee(info, datum.ty_op.ty.toIntern()) orelse break :blk false; // a slice, or a pointer to many
                var source = datum.ty_op.operand;
                while (true) {
                    const source_inst: u32 = @intFromEnum(source.toIndex() orelse break :blk false); // a constant address
                    const source_type = operandType(info, source_inst) orelse break :blk false; // not known
                    if (pointee(info, source_type) == child) break :blk self.isWhole(source);
                    // `x[0..]` is cast to a pointer to many, moved by 0, and cast back
                    source = sameAddress(info, source_inst) orelse break :blk false;
                }
            },
            .ptr_elem_ptr => blk: {
                const base, const index = elementAccess(info, info.tags[inst], datum).?; // it is one
                const counter = self.found.counterOf(info.tags, info.data, index) orelse break :blk false; // any index
                if (counter != .run_of) break :blk false;
                const runs = for (self.loops.items) |counted| {
                    if (counted.loop == counter.run_of) break counted.runs.constant;
                } else break :blk false;
                // `x[i][i]` only sets the diagonal
                break :blk arrayLength(info, base) == runs and !self.isIndexedBy(base, counter.run_of) and self.isWhole(base);
            },
            else => false, // not known
        };
    }

    /// What a cast or `+ 0` makes this pointer from.
    fn sameAddress(info: *const FnInfo, inst: u32) ?Ref {
        const datum = info.data[inst];
        switch (info.tags[inst]) {
            .ptr_cast => return datum.ty_op.operand,
            .ptr_add => {
                const offset: Ref = @enumFromInt(info.extra[datum.ty_pl.payload + 1]);
                if (constantIndex(info, offset) != 0) return null;
                return @enumFromInt(info.extra[datum.ty_pl.payload]);
            },
            else => return null, // points somewhere else
        }
    }

    /// Whether the counter of this loop already chose an element on the way to this pointer. Looks through
    /// the same instructions as `isWhole`.
    fn isIndexedBy(self: *const FillingLoops, pointer: Ref, loop: u32) bool {
        const info = self.info;
        const inst: u32 = @intFromEnum(pointer.toIndex() orelse return false); // a constant has no counter
        const datum = info.data[inst];
        return switch (info.tags[inst]) {
            .struct_field_ptr => self.isIndexedBy(@enumFromInt(info.extra[datum.ty_pl.payload]), loop),
            .struct_field_ptr_index_0, .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3 => self.isIndexedBy(datum.ty_op.operand, loop),
            .ptr_cast, .ptr_add => if (sameAddress(info, inst)) |source| self.isIndexedBy(source, loop) else false,
            .ptr_elem_ptr => blk: {
                const base, const index = elementAccess(info, info.tags[inst], datum).?; // it is one
                const counter = self.found.counterOf(info.tags, info.data, index) orelse break :blk self.isIndexedBy(base, loop); // any index
                break :blk (counter == .run_of and counter.run_of == loop) or self.isIndexedBy(base, loop);
            },
            else => false, // `isWhole` stops here too
        };
    }

    /// Whether a function can't write a part of an array through this argument.
    fn isKept(self: *const FillingLoops, arg: Ref) bool {
        const info = self.info;
        const ty = valueType(info, arg) orelse return false; // not known
        if (isPlain(info, ty)) return true;
        const key = info.ip.indexToKey(ty);
        if (key != .ptr_type) return false; // can hold a pointer
        if (key.ptr_type.flags.is_const) return elementContent(info.ip, key.ptr_type.child, 0) != .pointers;
        return key.ptr_type.flags.size == .one and hasOnlyPlainFields(info, key.ptr_type.child, 0) and self.isWhole(arg);
    }

    fn valueType(info: *const FnInfo, value: Ref) ?InternPool.Index {
        if (value.toInterned()) |constant| return info.ip.typeOf(constant);
        const inst: u32 = @intFromEnum(value.toIndex().?); // no constant
        return switch (info.tags[inst]) {
            // Has the type of its operands
            .div_trunc, .div_floor, .div_ceil, .div_exact, .rem, .mod => valueType(info, info.data[inst].bin_op.lhs),
            else => operandType(info, inst),
        };
    }

    /// Whether this is a number, or a struct of numbers and pointers to constants without pointers in them. No
    /// array can be written through a pointer to it.
    fn hasOnlyPlainFields(info: *const FnInfo, ty: InternPool.Index, depth: u8) bool {
        if (depth > 8) return false; // nested too deeply
        if (ty == .slice_const_u8_type or ty == .slice_const_u8_sentinel_0_type or isPlain(info, ty)) return true;
        return switch (info.ip.indexToKey(ty)) {
            .ptr_type => |ptr| depth > 0 and ptr.flags.is_const and elementContent(info.ip, ptr.child, 0) == .plain,
            .struct_type => blk: {
                if (elementContent(info.ip, ty, 0) == .unsupported) break :blk false;
                for (info.ip.loadStructType(ty).field_types.get(info.ip)) |field| {
                    if (!hasOnlyPlainFields(info, field, depth + 1)) break :blk false;
                }
                break :blk true;
            },
            else => false, // can hold an array
        };
    }

    fn isPlain(info: *const FnInfo, ty: InternPool.Index) bool {
        return switch (info.ip.indexToKey(ty)) {
            .int_type, .enum_type => true,
            .simple_type => |simple| simple != .anyopaque,
            else => false,
        };
    }

    fn pointee(info: *const FnInfo, ty: InternPool.Index) ?InternPool.Index {
        const key = info.ip.indexToKey(ty);
        return if (key == .ptr_type and key.ptr_type.flags.size == .one) key.ptr_type.child else null;
    }
};

fn isLong(counted: counted_loops.CountedLoop) bool {
    return counted.runs == .constant and counted.runs.constant > counted_loops.max_runs;
}

/// The number of elements of an array, or of the array that a pointer points to. Null for a slice.
fn arrayLength(info: *const FnInfo, base: Ref) ?u64 {
    if (base.toInterned()) |value| {
        const key = info.ip.indexToKey(value);
        if (key == .slice) return constantInt(info.ip, key.slice.len);
    }
    const element = elementType(info, base) orelse return null; // not known
    return if (element.len == 0) null else element.len;
}

/// The array, or the pointer or slice to it, and the index of an access to an element.
fn elementAccess(info: *const FnInfo, tag: Tag, datum: Data) ?struct { Ref, Ref } {
    return switch (tag) {
        .array_elem_val, .slice_elem_val, .ptr_elem_val => .{ datum.bin_op.lhs, datum.bin_op.rhs },
        .ptr_elem_ptr, .slice_elem_ptr => .{
            @enumFromInt(info.extra[datum.ty_pl.payload]),
            @enumFromInt(info.extra[datum.ty_pl.payload + 1]),
        },
        else => null,
    };
}

/// The instructions that make what a loop indexes with its counter, e.g. "2, 7". Lists only those
/// that are proven to have as many elements as there are runs, or only the others.
fn sweptBases(info: *const FnInfo, loop: u32, which: enum { all, same_length, others }) []const u8 {
    const counted = info.counted.byLoop(loop).?;
    var list: []const u8 = "";
    for (info.tags, info.data) |tag, datum| {
        const base, const index = elementAccess(info, tag, datum) orelse continue; // does something else
        const base_inst = base.toIndex() orelse continue; // a constant, whose elements are never merged
        const counter = info.counted.counterOf(info.tags, info.data, index) orelse continue; // not a counter
        if (counter != .run_of or counter.run_of != loop) continue;
        if (which != .all) {
            const is_same = switch (counted.runs) {
                .constant => |runs| arrayLength(info, base) == runs,
                .slice => std.mem.indexOfScalar(u32, counted.same_length, @intFromEnum(sliceOfPointer(info, base_inst))) != null,
            };
            if (is_same != (which == .same_length)) continue;
        }
        list = clr_allocator.allocPrint(info.arena, "{s}{s}{d}", .{ list, if (list.len == 0) "" else ", ", @intFromEnum(base_inst) }, null);
    }
    return list;
}

/// Like `sweptBases`, but lists the InternPool indices of constants, which can be addresses of globals.
fn sweptConstants(info: *const FnInfo, loop: u32, which: enum { same_length, others }) []const u8 {
    const counted = info.counted.byLoop(loop).?;
    var list: []const u8 = "";
    for (info.tags, info.data) |tag, datum| {
        const base, const index = elementAccess(info, tag, datum) orelse continue; // does something else
        const base_value = base.toInterned() orelse continue; // see sweptBases
        const counter = info.counted.counterOf(info.tags, info.data, index) orelse continue; // not a counter
        if (counter != .run_of or counter.run_of != loop) continue;
        const is_same = counted.runs == .constant and arrayLength(info, base) == counted.runs.constant;
        if (is_same != (which == .same_length)) continue;
        registerAddress(info, base_value); // merges the elements before the loop if that is needed
        list = clr_allocator.allocPrint(info.arena, "{s}{s}{d}", .{ list, if (list.len == 0) "" else ", ", @intFromEnum(base_value) }, null);
    }
    return list;
}

/// The slice, if this is the pointer in it. Otherwise the instruction itself.
fn sliceOfPointer(info: *const FnInfo, inst: Air.Inst.Index) Air.Inst.Index {
    if (info.tags[@intFromEnum(inst)] != .slice_ptr) return inst;
    return info.data[@intFromEnum(inst)].ty_op.operand.toIndex() orelse inst; // a constant slice
}

/// Whether this is an array of elements that hold pointers, or a pointer or slice to such elements.
fn holdsPointers(info: *const FnInfo, base: Ref) bool {
    const element = elementType(info, base) orelse return false; // unknown, so nothing is proven
    return elementContent(info.ip, element.ty, 0) == .pointers;
}

const ElementType = struct {
    ty: InternPool.Index,
    /// 0 if the type doesn't tell the length, e.g. for a slice
    len: u64,
};

/// The type of what an array, or a pointer or slice to its elements, holds.
fn elementType(info: *const FnInfo, base: Ref) ?ElementType {
    const ty = if (base.toInterned()) |value| info.ip.typeOf(value) else blk: {
        const inst: u32 = @intFromEnum(base.toIndex().?);
        break :blk switch (info.tags[inst]) {
            // An element that is an array again
            .array_elem_val, .slice_elem_val, .ptr_elem_val => (elementType(info, info.data[inst].bin_op.lhs) orelse return null).ty,
            else => operandType(info, inst) orelse return null,
        };
    };
    if (ty == .none or isWellKnownType(ty)) return null; // slices of u8 are the only ones that can be indexed
    const child = switch (info.ip.indexToKey(ty)) {
        .array_type => |arr| return .{ .ty = arr.child, .len = arr.len },
        .ptr_type => |ptr| ptr.child,
        else => return null, // e.g. a vector
    };
    if (isWellKnownType(child)) return .{ .ty = child, .len = 0 };
    const child_key = info.ip.indexToKey(child);
    if (child_key == .array_type) return .{ .ty = child_key.array_type.child, .len = child_key.array_type.len };
    return .{ .ty = child, .len = 0 };
}

/// Payload for slice_ptr - extracts the pointer from a slice.
/// ty_op format: operand is the slice value.
fn payloadSlicePtr(info: *const FnInfo, datum: Data) []const u8 {
    // Read ty_op as raw bytes to get the operand
    const raw_ptr: [*]const u32 = @ptrCast(&datum);
    // ty_op: { ty: Ref (u32), operand: Ref (u32) }
    const operand_raw: u32 = raw_ptr[1];
    const operand_ref: Ref = @enumFromInt(operand_raw);
    const slice: ?usize = if (operand_ref.toIndex()) |idx| @intFromEnum(idx) else null;
    return clr_allocator.allocPrint(info.arena, ".{{ .slice = {?d} }}", .{slice}, null);
}

/// Payload for slice - creates a slice from a pointer with bounds.
/// ty_pl format: ty is the result slice type, payload is Bin (lhs=ptr, rhs=len).
fn payloadSlice(info: *const FnInfo, datum: Data) []const u8 {
    // Extract the pointer operand from Bin payload
    // This is crucial: the slice should use the SAME region as the source pointer
    const payload_index = datum.ty_pl.payload;
    const ptr_raw = info.extra[payload_index];
    const ptr_ref: Ref = @enumFromInt(ptr_raw);
    const ptr_src = srcString(info, ptr_ref);

    // The result type is a slice (pointer to region)
    const type_str = instTypeString(info, datum.ty_pl.ty);
    return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s}, .ptr = {s} }}", .{ type_str, ptr_src }, null);
}

/// Payload for array_to_slice - converts array/many-pointer to slice.
/// ty_op format: operand is the array/many-pointer value.
fn payloadArrayToSlice(info: *const FnInfo, datum: Data) []const u8 {
    // Read ty_op as raw bytes to get the operand
    const raw_ptr: [*]const u32 = @ptrCast(&datum);
    // ty_op: { ty: Ref (u32), operand: Ref (u32) }
    const operand_raw: u32 = raw_ptr[1];
    const operand_ref: Ref = @enumFromInt(operand_raw);
    const source_str = srcString(info, operand_ref);
    // A pointer to a part, like `array[0..4]`, is a cast of the address
    const is_variable = if (operand_ref.toIndex()) |idx| @intFromEnum(idx) < info.tags.len and info.tags[@intFromEnum(idx)] == .alloc else false;
    return clr_allocator.allocPrint(info.arena, ".{{ .source = {s}{s} }}", .{ source_str, if (is_variable) ", .is_whole = true" else "" }, null);
}

/// Payload for ptr_add/ptr_sub - pointer arithmetic.
/// ty_pl with Bin payload: lhs = pointer, rhs = offset.
fn payloadPtrAdd(info: *const FnInfo, datum: Data) []const u8 {
    const payload_index = datum.ty_pl.payload;
    // Bin: lhs (Ref as u32), rhs (Ref as u32)
    const lhs_raw = info.extra[payload_index];
    const rhs_raw = info.extra[payload_index + 1];
    const lhs_ref: Ref = @enumFromInt(lhs_raw);
    const rhs_ref: Ref = @enumFromInt(rhs_raw);
    const ptr_str = srcString(info, lhs_ref);
    return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {s}, .offset_is_zero = {any} }}", .{ ptr_str, isZeroRef(info, rhs_ref) }, null);
}

fn isZeroRef(info: *const FnInfo, ref: Ref) bool {
    const interned_idx = ref.toInterned() orelse return false;
    const key = info.ip.indexToKey(interned_idx);
    if (key != .int) return false;
    return switch (key.int.storage) {
        .u64 => |value| value == 0,
        .i64 => |value| value == 0,
        .big_int => |value| value.eqlZero(),
    };
}

/// Payload for ret_safe - just the src, caller_refinements and return_gid come from State.
fn payloadRetSafe(info: *const FnInfo, datum: Data) []const u8 {
    const src_str = srcString(info, datum.un_op);
    const is_error = if (datum.un_op.toInterned()) |interned_idx| blk: {
        const key = info.ip.indexToKey(interned_idx);
        break :blk key == .error_union and key.error_union.val == .err_name;
    } else false;
    if (is_error) {
        return clr_allocator.allocPrint(info.arena, ".{{ .src = {s}, .is_error = true }}", .{src_str}, null);
    }
    return clr_allocator.allocPrint(info.arena, ".{{ .src = {s} }}", .{src_str}, null);
}

/// Payload for alloc - extracts pointee type from the pointer type.
fn payloadAlloc(info: *const FnInfo, datum: Data) []const u8 {
    const ptr_type = datum.ty.toIntern();
    // Extract pointee type from pointer type
    const pointee_type: InternPool.Index = switch (ptr_type) {
        // Well-known pointer types - extract pointee directly
        .manyptr_u8_type, .manyptr_const_u8_type => .u8_type,
        .manyptr_const_u8_sentinel_0_type => .u8_type,
        .slice_const_u8_type, .slice_const_u8_sentinel_0_type => .u8_type,
        else => blk: {
            // For other types, look up in InternPool
            const ptr_key = info.ip.indexToKey(ptr_type);
            break :blk switch (ptr_key) {
                .ptr_type => |p| p.child,
                else => .none, // fallback
            };
        },
    };
    const pointee_str = typeToString(info.name_map, info.field_map, info.arena, info.ip, pointee_type);
    return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s} }}", .{pointee_str}, null);
}

/// Helper to get an aggregate element as a source string.
/// Returns a simple .inst or .interned source format.
fn getAggregateElement(info: *const FnInfo, payload_index: usize, offset: usize) []const u8 {
    if (payload_index + offset >= info.extra.len) {
        return ".{ .inst = 0 }";
    }
    const raw = info.extra[payload_index + offset];
    const ref: Ref = @enumFromInt(raw);
    // Use simple formatting to avoid complex lookups that might crash in DLL context
    if (ref == .none) {
        return ".{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }";
    }
    if (ref.toIndex()) |idx| {
        return clr_allocator.allocPrint(info.arena, ".{{ .inst = {d} }}", .{@intFromEnum(idx)}, null);
    }
    if (ref.toInterned()) |interned_idx| {
        const ip_idx: u32 = @intFromEnum(interned_idx);
        // The analysis takes the type from the aggregate, but it has to be told about a null
        const type_str = nullTypeString(info, interned_idx) orelse ".{ .scalar = .{} }";
        return clr_allocator.allocPrint(info.arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = {s}{s} }} }}", .{ ip_idx, type_str, valueString(info.arena, info.ip, interned_idx) }, null);
    }
    // Fallback
    return ".{ .inst = 0 }";
}

/// Payload for aggregate_init (creates struct/array/tuple)
fn payloadAggregateInit(info: *const FnInfo, datum: Data) []const u8 {
    const result_type = datum.ty_pl.ty.toIntern();
    const type_key = info.ip.indexToKey(result_type);
    const is_sampled = type_key == .array_type and isSampledArray(info.ip, type_key.array_type);
    const type_str = if (is_sampled) blk: {
        // `Inst.setSampled` merges the elements once all of them have their values
        const child_str = typeToString(info.name_map, info.field_map, info.arena, info.ip, type_key.array_type.child);
        break :blk clr_allocator.allocPrint(info.arena, "{s}{d}, .to = &{s} }} }}", .{ array_type_prefix, type_key.array_type.len, child_str }, null);
    } else typeToString(info.name_map, info.field_map, info.arena, info.ip, result_type);

    // Get element count from the type
    const elem_count: usize = switch (type_key) {
        .struct_type => blk: {
            const loaded = info.ip.loadStructType(result_type);
            break :blk loaded.field_types.get(info.ip).len;
        },
        .tuple_type => |t| t.types.len,
        .array_type => |a| @intCast(a.len),
        .vector_type => |v| v.len,
        else => 0,
    };

    // Build elements dynamically for any count
    if (elem_count == 0) {
        return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s}, .elements = &.{{}} }}", .{type_str}, null);
    }

    // Extract payload index - use raw pointer access for DLL safety
    const raw_ptr: [*]const u32 = @ptrCast(&datum);
    // ty_pl: { ty: Ref (u32), payload: u32 }
    const payload_index: usize = @intCast(raw_ptr[1]);

    // lib/ gives long arrays one shared state and reads only the first element
    const emitted_count = switch (type_key) {
        .array_type, .vector_type => if (elem_count > max_array_elements and !is_sampled) 1 else elem_count,
        else => elem_count,
    };
    const elements = _aggregateElements(info, payload_index, emitted_count);
    return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s}, .elements = &.{{ {s} }} }}", .{ type_str, elements }, null);
}

/// Longest array whose elements are all emitted.
const max_array_elements = 16;

/// How many elements lib/ keeps for a longer array: the first, the second and one for the rest.
const sample_len = 3;

/// Comma-separated sources of the first `count` elements of an aggregate.
/// Exported for testing.
pub fn _aggregateElements(info: *const FnInfo, payload_index: usize, count: usize) []const u8 {
    const elements = info.arena.alloc([]const u8, count) catch @panic("out of memory");
    for (elements, 0..) |*element, i| element.* = getAggregateElement(info, payload_index, i);
    return std.mem.join(info.arena, ", ", elements) catch @panic("out of memory");
}

/// Extract the return type string for a function given its InternPool index.
/// Returns the type as a Type union initializer string (e.g., ".{ .scalar = .{} }").
/// Used to initialize return slots with proper type structure.
/// Special case: if return type is std.mem.Allocator, emits allocator type with type_id from FQN.
pub fn extractFunctionReturnType(
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *FieldHashMap,
    arena: std.mem.Allocator,
    ip: *const InternPool,
    func_ip_idx: InternPool.Index,
) []const u8 {
    // Get function and its type
    const func_key = ip.indexToKey(func_ip_idx);
    const func_ty = switch (func_key) {
        .func => |f| f.ty,
        else => return ".{ .unimplemented = {} }", // unhandled function type
    };

    // Get function type to access return_type
    const func_type_key = ip.indexToKey(func_ty);
    const return_type_idx = switch (func_type_key) {
        .func_type => |ft| ft.return_type,
        else => return ".{ .unimplemented = {} }", // unhandled function type
    };

    // Special case: if return type is std.mem.Allocator, emit allocator type with type_id
    // This handles the MkAllocator case - calls like gpa.allocator() that return Allocator
    if (isAllocatorType(ip, return_type_idx)) {
        // Get callee's FQN to compute type_id
        const nav = switch (func_key) {
            .func => |f| ip.getNav(f.owner_nav),
            else => return ".{ .allocator = .{ .type_id = 0 } }", // fallback
        };
        const fqn = nav.fqn.toSlice(ip);
        const type_id = fqnTypeId(fqn);
        // Register name for error messages
        const type_name = extractTypeFromAllocatorMethod(fqn);
        if (name_map.get(type_id) == null) {
            name_map.put(arena, type_id, type_name) catch {};
        }
        return clr_allocator.allocPrint(arena, ".{{ .allocator = .{{ .type_id = {d} }} }}", .{type_id}, null);
    }

    // Convert return type to string
    return typeToString(name_map, field_map, arena, ip, return_type_idx);
}

/// Type strings of a function's parameters, in order.
pub fn extractFunctionParamTypes(
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *FieldHashMap,
    arena: std.mem.Allocator,
    ip: *const InternPool,
    func_ip_idx: InternPool.Index,
) []const []const u8 {
    const func_type = ip.indexToKey(ip.indexToKey(func_ip_idx).func.ty).func_type;
    const param_types = func_type.param_types.get(ip);
    const result = arena.alloc([]const u8, param_types.len) catch @panic("out of memory");
    for (result, param_types) |*param_str, param_type| {
        param_str.* = typeToString(name_map, field_map, arena, ip, param_type);
    }
    return result;
}

/// Extract the actual function InternPool index from a function pointer constant.
/// When we have `const fp = &myFunction`, the interned value is a pointer to the function.
/// This extracts the underlying function's IP index if possible.
/// Returns null if the value is not a function pointer constant.
fn extractFunctionFromPointer(ip: *const InternPool, ip_idx: InternPool.Index) ?InternPool.Index {
    const val_key = ip.indexToKey(ip_idx);

    // Check if it's already a function (not a pointer)
    switch (val_key) {
        .func => return ip_idx, // Already a function, return as-is
        .ptr => |ptr| {
            // It's a pointer - check if it points to a function via nav
            switch (ptr.base_addr) {
                .nav => |nav_idx| {
                    // Get the nav to access its function value if fully resolved
                    const nav = ip.getNav(nav_idx);
                    // The type can be resolved before the value is
                    const resolved = nav.resolved orelse return null;
                    if (resolved.value == .none) return null;
                    const func_index = resolved.value;
                    // Verify the resolved value is actually a function
                    const func_key = ip.indexToKey(func_index);
                    if (func_key == .func) {
                        return func_index;
                    }
                    return null;
                },
                else => return null,
            }
        },
        else => return null,
    }
}

/// Extract return type from a function or pointer-to-function TYPE.
/// Used as a fallback when extractFunctionFromPointer fails but we still have type info.
/// Handles both direct func_type and ptr_type pointing to func_type.
/// Returns null if the type is not a function or pointer to function.
fn extractReturnTypeFromPtrType(
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *FieldHashMap,
    arena: std.mem.Allocator,
    ip: *const InternPool,
    ip_idx: InternPool.Index,
) ?[]const u8 {
    // Get the type of this value
    const val_type = ip.typeOf(ip_idx);
    const type_key = ip.indexToKey(val_type);

    // Get the return type, handling both direct func_type and ptr_type -> func_type
    const return_type_idx = switch (type_key) {
        .func_type => |ft| ft.return_type, // Direct function type
        .ptr_type => |pt| blk: {
            // Pointer to function - get the child func_type
            const func_type_key = ip.indexToKey(pt.child);
            break :blk switch (func_type_key) {
                .func_type => |ft| ft.return_type,
                else => return null,
            };
        },
        else => return null,
    };

    // Convert return type to string
    return typeToString(name_map, field_map, arena, ip, return_type_idx);
}

/// Extract type info for AllocCreate payload.
/// allocator.create(T) returns Allocator.Error!*T, so we unwrap error union then pointer.
/// NOTE: Returns ".{ .unimplemented = {} }" when type cannot be determined.
/// This will crash at runtime if the refinement is accessed, surfacing extraction failures.
fn extractAllocCreateType(info: *const FnInfo, datum: Data) []const u8 {
    const callee_ref = datum.pl_op.operand;
    const ip_idx = callee_ref.toInterned() orelse return ".{ .unimplemented = {} }";

    // Get function and its type
    const func_key = info.ip.indexToKey(ip_idx);
    const func_ty = switch (func_key) {
        .func => |f| f.ty,
        else => return ".{ .unimplemented = {} }",
    };

    // Get function type to access return_type
    const func_type_key = info.ip.indexToKey(func_ty);
    const return_type = switch (func_type_key) {
        .func_type => |ft| ft.return_type,
        else => return ".{ .unimplemented = {} }",
    };

    // Return type is Allocator.Error!*T - unwrap error union to get *T
    const ptr_type: InternPool.Index = blk: {
        const return_key = info.ip.indexToKey(return_type);
        break :blk switch (return_key) {
            .error_union_type => |eu| eu.payload_type,
            .ptr_type => return_type, // Already unwrapped
            else => return ".{ .unimplemented = {} }",
        };
    };

    // Now unwrap *T to get T
    const pointee_type: InternPool.Index = blk: {
        const ptr_key = info.ip.indexToKey(ptr_type);
        break :blk switch (ptr_key) {
            .ptr_type => |p| p.child,
            else => return ".{ .unimplemented = {} }",
        };
    };

    return typeToString(info.name_map, info.field_map, info.arena, info.ip, pointee_type);
}

/// Extract element type T from allocator.alloc() return type Allocator.Error![]T
fn extractAllocAllocType(info: *const FnInfo, datum: Data) []const u8 {
    const callee_ref = datum.pl_op.operand;
    const ip_idx = callee_ref.toInterned() orelse return ".{ .unimplemented = {} }";

    // Get function and its type
    const func_key = info.ip.indexToKey(ip_idx);
    const func_ty = switch (func_key) {
        .func => |f| f.ty,
        else => return ".{ .unimplemented = {} }",
    };

    // Get function type to access return_type
    const func_type_key = info.ip.indexToKey(func_ty);
    const return_type = switch (func_type_key) {
        .func_type => |ft| ft.return_type,
        else => return ".{ .unimplemented = {} }",
    };

    // Return type is Allocator.Error![]T or ?[]T - unwrap to get []T
    const slice_type: InternPool.Index = blk: {
        const return_key = info.ip.indexToKey(return_type);
        break :blk switch (return_key) {
            .error_union_type => |eu| eu.payload_type,
            .opt_type => |child| child, // remap returns ?[]T
            .ptr_type => return_type, // Already unwrapped
            else => return ".{ .unimplemented = {} }",
        };
    };

    // Now unwrap []T to get element type T
    // Slice is ptr_type with .flags.size = .slice
    const element_type: InternPool.Index = blk: {
        const slice_key = info.ip.indexToKey(slice_type);
        break :blk switch (slice_key) {
            .ptr_type => |p| p.child,
            else => return ".{ .unimplemented = {} }",
        };
    };

    return typeToString(info.name_map, info.field_map, info.arena, info.ip, element_type);
}

/// Payload for struct_field_ptr_index_N - gets pointer to a struct field.
/// Field names are looked up at runtime via ctx.getFieldId(type_id, field_index).
fn payloadStructFieldPtr(info: *const FnInfo, datum: Data, field_index: usize) []const u8 {
    // ty_op.ty is the result type (pointer to field), ty_op.operand is the base struct pointer
    const ty_str = instTypeString(info, datum.ty_op.ty);
    const base_src = srcString(info, datum.ty_op.operand);

    // Extract container type_id from operand's type (pointer to struct -> struct type)
    // Also check if the container is a packed struct
    var type_id: u32 = 0;
    var is_packed: bool = false;

    const operand_type: ?InternPool.Index = if (datum.ty_op.operand.toIndex()) |idx|
        getInstResultType(info.ip, info.tags, info.data, @intFromEnum(idx))
    else if (datum.ty_op.operand.toInterned()) |interned_idx|
        info.ip.typeOf(interned_idx)
    else
        null;

    if (operand_type) |ptr_type_idx| {
        const ptr_key = info.ip.indexToKey(ptr_type_idx);
        if (ptr_key == .ptr_type) {
            const child_idx = ptr_key.ptr_type.child;
            type_id = @intFromEnum(child_idx);
            // Check if the container is a packed struct
            const child_key = info.ip.indexToKey(child_idx);
            if (child_key == .struct_type) {
                const loaded = info.ip.loadStructType(child_idx);
                is_packed = loaded.layout == .@"packed";
            }
        }
    }

    if (is_packed) {
        return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .field_index = {d}, .ty = {s}, .type_id = {d}, .is_packed = true }}", .{ base_src, field_index, ty_str, type_id }, null);
    } else {
        return clr_allocator.allocPrint(info.arena, ".{{ .base = {s}, .field_index = {d}, .ty = {s}, .type_id = {d} }}", .{ base_src, field_index, ty_str, type_id }, null);
    }
}

/// Payload for struct_field_val - extracts a field value from a struct by value.
/// Uses ty_pl with StructField payload: struct_operand and field_index.
/// Field names are looked up at runtime via ctx.getFieldId(type_id, field_index).
fn payloadStructFieldVal(info: *const FnInfo, datum: Data) []const u8 {
    // ty_pl has ty (Ref) and payload index (u32)
    const ty_str = instTypeString(info, datum.ty_pl.ty);
    const payload_index = datum.ty_pl.payload;

    // StructField: struct_operand (Ref as u32), field_index (u32)
    const struct_operand_raw = info.extra[payload_index];
    const field_index = info.extra[payload_index + 1];

    // Convert the raw u32 to a Ref and extract the index
    const struct_operand: Ref = @enumFromInt(struct_operand_raw);
    const operand: ?usize = if (struct_operand.toIndex()) |idx| @intFromEnum(idx) else null;

    return clr_allocator.allocPrint(info.arena, ".{{ .operand = {?d}, .field_index = {d}, .ty = {s} }}", .{ operand, field_index, ty_str }, null);
}

/// Payload for field_parent_ptr - gets parent container pointer from field pointer.
/// Uses ty_pl with FieldParentPtr payload: field_ptr and field_index.
fn payloadFieldParentPtr(info: *const FnInfo, datum: Data) []const u8 {
    // ty_pl has ty (result type - pointer to parent) and payload index
    const ty_str = instTypeString(info, datum.ty_pl.ty);
    const payload_index = datum.ty_pl.payload;

    // FieldParentPtr: field_ptr (Ref as u32), field_index (u32)
    const field_ptr_raw = info.extra[payload_index];
    const field_index = info.extra[payload_index + 1];

    // Convert the raw u32 to a Ref and use srcString
    const field_ptr_ref: Ref = @enumFromInt(field_ptr_raw);
    const field_ptr_str = srcString(info, field_ptr_ref);

    // Extract container type_id from pointer type (pointer -> container)
    const ptr_type_key = info.ip.indexToKey(datum.ty_pl.ty.toIntern());
    const type_id: u32 = if (ptr_type_key == .ptr_type) @intFromEnum(ptr_type_key.ptr_type.child) else 0;

    return clr_allocator.allocPrint(info.arena, ".{{ .field_ptr = {s}, .field_index = {d}, .ty = {s}, .type_id = {d} }}", .{ field_ptr_str, field_index, ty_str, type_id }, null);
}

/// Payload for br (branch to block with value).
/// Transfers properties from operand to target block.
fn payloadBr(info: *const FnInfo, datum: Data) []const u8 {
    const block_inst = @intFromEnum(datum.br.block_inst);
    const operand = datum.br.operand;
    const src_str = srcString(info, operand);
    return clr_allocator.allocPrint(info.arena, ".{{ .block = {d}, .src = {s} }}", .{ block_inst, src_str }, null);
}

/// Payload for repeat - extracts the loop instruction index.
fn payloadRepeat(info: *const FnInfo, datum: Data) []const u8 {
    const loop_inst = @intFromEnum(datum.repeat.loop_inst);
    return clr_allocator.allocPrint(info.arena, ".{{ .loop_inst = {d} }}", .{loop_inst}, null);
}

/// Payload for switch_dispatch - dispatches to another case of a loop_switch_br.
/// Uses the br field: block_inst is the loop_switch_br instruction, operand is target case value.
fn payloadSwitchDispatch(info: *const FnInfo, datum: Data) []const u8 {
    const loop_switch_inst: u32 = @intFromEnum(datum.br.block_inst);
    const operand = datum.br.operand;

    // Find target case by matching operand against case items
    var target_case: u32 = 0; // Default to case 0 if not found
    if (extractSwitchBrBodies(info.arena, info.ip, loop_switch_inst, info.tags, info.data, info.extra)) |bodies| {
        // Match operand against each case's first_item
        for (bodies.cases, 0..) |case, i| {
            if (case.first_item) |item| {
                if (@intFromEnum(item) == @intFromEnum(operand)) {
                    target_case = @intCast(i);
                    break;
                }
            }
        }
    }

    return clr_allocator.allocPrint(info.arena, ".{{ .loop_switch_inst = {d}, .target_case = {d} }}", .{ loop_switch_inst, target_case }, null);
}

/// Payload for block - extracts the block's result type.
fn payloadBlock(info: *const FnInfo, datum: Data) []const u8 {
    // Unit tests can leave the type out, which means void
    if (datum.ty_pl.ty.ip_index == .none) return ".{ .ty = .{ .void = {} } }";
    return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s} }}", .{instTypeString(info, datum.ty_pl.ty)}, null);
}

/// Generate a single inst line for a given tag and data.
/// Exposed for testing with underscore prefix to indicate internal use.
/// arg_counter tracks sequential arg indices (may differ from zir_param_index).
pub fn _instLine(info: *const FnInfo, tag: Tag, datum: Data, inst_index: usize, arg_counter: ?*u32) []const u8 {
    return switch (tag) {
        .call, .call_always_tail, .call_never_tail, .call_never_inline => blk: {
            if (isDebugCall(info.ip, datum)) {
                break :blk clr_allocator.allocPrint(info.arena, "    try Inst.apply(state, {d}, .{{ .noop_debug = .{{}} }});\n", .{inst_index}, null);
            }
            // All allocator operations handled by runtime call filter in memory_safety.call():
            // - AllocCreate, AllocDestroy, AllocAlloc, AllocFree
            // - alignedAlloc, resize, realloc, remap
            // - dupe, dupeSentinel
            // - ArenaAllocator.init, ArenaAllocator.deinit
            // MkAllocator is handled by extractFunctionReturnType emitting .allocator type
            // when the return type is std.mem.Allocator. Arena linking is done in memory_safety.call().
            const call_parts = payloadCallParts(info, datum);
            const fqn = getCallFqn(info.ip, datum) orelse "";
            if (isHashMapHeaderFqn(fqn)) {
                break :blk clr_allocator.allocPrint(info.arena, "    try Inst.apply(state, {d}, .{{ .hashmap_header = .{{ .self = ({s})[0], .ty = {s} }} }});\n", .{ inst_index, call_parts.args, call_parts.return_type }, null);
            }
            if (allocatedElements(info, datum, fqn)) |elements| {
                // Every element gets an entity of its own, like those of a short array
                const element_type = typeToString(info.name_map, info.field_map, info.arena, info.ip, elements.ty);
                break :blk clr_allocator.allocPrint(info.arena,
                    \\    try Inst.call(state, {d}, {s}, .{{ .errorunion = .{{ .to = &.{{ .pointer = .{{ .to = &.{{ .array = .{{ .len = {d}, .is_sample = {}, .to = &{s} }} }} }} }} }} }}, {s}, "{s}");
                    \\    Inst.setAllocatedLength(state, {d}, {d});
                    \\
                , .{ inst_index, call_parts.called, elements.len, elements.is_sample, element_type, call_parts.args, fqn, inst_index, elements.len }, null);
            }
            break :blk clr_allocator.allocPrint(info.arena, "{s}    try Inst.call(state, {d}, {s}, {s}, {s}, \"{s}\");\n", .{ FillingLoops.passWholeLine(info, datum), inst_index, call_parts.called, call_parts.return_type, call_parts.args, fqn }, null);
        },
        .store, .store_safe => blk: {
            // Check if storing a function pointer constant
            // Only check for fnptr if the source is an interned value (not a well-known type)
            if (datum.bin_op.rhs.toInterned()) |interned_idx| {
                // Skip well-known types like .undef, .void_type etc. which don't have valid IP entries in tests
                if (!isWellKnownIndex(interned_idx)) {
                    const ty = info.ip.typeOf(interned_idx);
                    if (!isWellKnownType(ty)) {
                        const type_key = info.ip.indexToKey(ty);
                        if (type_key == .ptr_type and info.ip.indexToKey(type_key.ptr_type.child) == .func_type) {
                            // Function pointer constant - use storeFnptr
                            if (extractFunctionFromPointer(info.ip, interned_idx)) |func_idx| {
                                // Add to call targets so the function is included in tree shaking
                                const func_type = info.ip.indexToKey(func_idx).func;
                                const func_type_key = info.ip.indexToKey(func_type.ty);
                                const arity: u32 = if (func_type_key == .func_type)
                                    @intCast(func_type_key.func_type.param_types.len)
                                else
                                    0;
                                info.call_targets.append(clr_allocator.allocator(), .{
                                    .index = @intFromEnum(func_idx),
                                    .arity = arity,
                                    .fqn = getFunctionFqn(info.ip, func_idx),
                                }) catch {};
                                // Get ptr string
                                const ptr_str: []const u8 = if (datum.bin_op.lhs.toIndex()) |idx|
                                    clr_allocator.allocPrint(info.arena, ".{{ .inst = {d} }}", .{@intFromEnum(idx)}, null)
                                else if (datum.bin_op.lhs.toInterned()) |ptr_interned_idx| blk2: {
                                    // Register globals (side effect)
                                    registerAddress(info, ptr_interned_idx);
                                    const ptr_ip_idx: u32 = @intFromEnum(ptr_interned_idx);
                                    const ptr_ty = info.ip.typeOf(ptr_interned_idx);
                                    const ptr_ty_str = typeToString(null, null, info.arena, info.ip, ptr_ty);
                                    break :blk2 clr_allocator.allocPrint(info.arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = {s} }} }}", .{ ptr_ip_idx, ptr_ty_str }, null);
                                } else ".{ .interned = .{ .ip_idx = 0, .ty = .{ .unimplemented = {} } } }";
                                break :blk clr_allocator.allocPrint(info.arena, "    try Inst.storeFnptr(state, {d}, {s}, fn_{d});\n", .{ inst_index, ptr_str, @intFromEnum(func_idx) }, null);
                            }
                        }
                    }
                }
            }
            // Regular store - use standard apply
            const tag_payload = payload(info, tag, datum, arg_counter, inst_index);
            break :blk clr_allocator.allocPrint(info.arena, "    try Inst.apply(state, {d}, .{{ .{s} = {s} }});\n", .{ inst_index, altName(tag), tag_payload }, null);
        },
        else => blk: {
            const tag_payload = payload(info, tag, datum, arg_counter, inst_index);
            const name = switch (tag) {
                // Both have the same payload
                .bit_cast, .bit_cast_safe, .ptr_cast => if (wrapsNonNullPointer(info, datum)) "wrap_optional" else altName(tag),
                else => altName(tag),
            };
            const result = clr_allocator.allocPrint(info.arena, "    try Inst.apply(state, {d}, .{{ .{s} = {s} }});\n", .{ inst_index, name, tag_payload }, null);
            const merge_line = mergeLine(info, tag, datum) orelse "";
            const length_line = sliceLengthLine(info, tag, datum, inst_index) orelse "";
            break :blk clr_allocator.allocPrint(info.arena, "{s}{s}{s}", .{ merge_line, result, length_line }, null);
        },
    };
}

const AllocatedElements = struct {
    ty: InternPool.Index,
    /// How many lib/ tracks
    len: u64,
    /// Whether there are more, or an unknown number
    is_sample: bool,
};

/// The elements of `allocator.alloc(T, n)`, if they hold pointers.
fn allocatedElements(info: *const FnInfo, datum: Data, fqn: []const u8) ?AllocatedElements {
    const name = "mem.Allocator.alloc";
    const start = std.mem.indexOf(u8, fqn, name) orelse return null;
    const rest = fqn[start + name.len ..];
    if (rest.len != 0 and !std.mem.startsWith(u8, rest, "__")) return null; // e.g. allocSentinel

    const args_len = info.extra[datum.pl_op.payload];
    if (args_len == 0) return null; // not the function from std
    const constant_len = constantIndex(info, @enumFromInt(info.extra[datum.pl_op.payload + args_len]));
    if (constant_len == 0) return null;
    const is_sample = constant_len == null or constant_len.? > max_array_elements;

    var func_type = info.ip.indexToKey(info.ip.typeOf(datum.pl_op.operand.toInterned() orelse return null));
    if (func_type == .ptr_type) func_type = info.ip.indexToKey(func_type.ptr_type.child);
    if (func_type != .func_type) return null;
    const result = func_type.func_type.return_type;
    if (result == .none or isWellKnownType(result)) return null;
    const result_key = info.ip.indexToKey(result);
    if (result_key != .error_union_type) return null;
    const slice = result_key.error_union_type.payload_type;
    if (isWellKnownType(slice)) return null; // []const u8 holds no pointers
    const slice_key = info.ip.indexToKey(slice);
    if (slice_key != .ptr_type) return null;
    const element = slice_key.ptr_type.child;
    if (elementContent(info.ip, element, 0) != .pointers) return null;
    return .{ .ty = element, .len = if (is_sample) sample_len else constant_len.?, .is_sample = is_sample };
}

/// A cast to a pointer to a long array, from anything but a pointer to an equally long one, e.g.
/// for `items[0..20]`. The elements are merged, because the sample of what it points to isn't one of
/// the first 20 elements.
fn mergeLine(info: *const FnInfo, tag: Tag, datum: Data) ?[]const u8 {
    switch (tag) {
        .bit_cast, .bit_cast_safe, .ptr_cast => {},
        else => return null,
    }
    const operand = datum.ty_op.operand;
    if (operand.toIndex() == null) return null; // a constant
    const array = pointedToArrayType(info.ip, datum.ty_op.ty.ip_index) orelse return null;
    if (!isSampledArray(info.ip, array)) return null;
    if (operandType(info, @intFromEnum(operand.toIndex().?))) |from| {
        if (pointedToArrayType(info.ip, from)) |source| if (source.len == array.len and source.child == array.child) return null;
    }
    return clr_allocator.allocPrint(info.arena, "    Inst.mergeElements(state, {d});\n", .{@intFromEnum(operand.toIndex().?)}, null);
}

fn pointedToArrayType(ip: *const InternPool, ty: InternPool.Index) ?InternPool.Key.ArrayType {
    if (ty == .none or isWellKnownType(ty)) return null; // these are pointers to u8
    const key = ip.indexToKey(ty);
    if (key != .ptr_type or key.ptr_type.child == .none or isWellKnownType(key.ptr_type.child)) return null;
    const child = ip.indexToKey(key.ptr_type.child);
    return if (child == .array_type) child.array_type else null;
}

/// Whether lib/ only keeps a sample of the elements.
fn isSampledArray(ip: *const InternPool, array: InternPool.Key.ArrayType) bool {
    return array.len > max_array_elements and elementContent(ip, array.child, 0) == .pointers;
}

/// What an instruction tells about the length of a slice of pointers. Loops over it depend on that.
fn sliceLengthLine(info: *const FnInfo, tag: Tag, datum: Data, inst_index: usize) ?[]const u8 {
    switch (tag) {
        .aggregate_init => {
            const key = info.ip.indexToKey(datum.ty_pl.ty.toIntern());
            if (key != .array_type or !isSampledArray(info.ip, key.array_type)) return null;
            return clr_allocator.allocPrint(info.arena, "    try Inst.setSampled(state, {d});\n", .{inst_index}, null);
        },
        .array_to_slice => {
            const array = datum.ty_op.operand;
            if (array.toIndex() == null or !holdsPointers(info, array)) return null;
            if (elementType(info, array).?.len > max_array_elements) {
                return clr_allocator.allocPrint(info.arena, "    Inst.setSampledLength(state, {d});\n", .{inst_index}, null);
            }
            return clr_allocator.allocPrint(info.arena, "    Inst.setSliceLength(state, {d}, {d});\n", .{ inst_index, elementType(info, array).?.len }, null);
        },
        .load => {
            const ty = datum.ty_op.ty.toIntern();
            if (isWellKnownType(ty) or info.ip.indexToKey(ty) != .array_type) return null;
            const array = info.ip.indexToKey(ty).array_type;
            // Pointers to fewer elements know their length
            if (array.len < sample_len or array.len > max_array_elements or elementContent(info.ip, array.child, 0) != .pointers) return null;
            return clr_allocator.allocPrint(info.arena, "    try Inst.setLoadedLength(state, {d}, {d});\n", .{ inst_index, array.len }, null);
        },
        .ptr_slice_len_ptr => {
            if (isOnlyLoaded(info, inst_index)) return null;
            return clr_allocator.allocPrint(info.arena, "    Inst.forgetSliceLength(state, {s});\n", .{srcString(info, datum.ty_op.operand)}, null);
        },
        else => return null,
    }
}

const CheckedResult = struct { inst: u32, returned: bool };

/// The call or block whose result decides whether this branch runs, and what that is.
fn checkedResult(info: *const FnInfo, condition: Ref, is_true_branch: bool) ?CheckedResult {
    var inst: u32 = @intFromEnum(condition.toIndex() orelse return null); // a constant
    var returned = is_true_branch;
    while (inst < info.tags.len) switch (info.tags[inst]) {
        .not => {
            inst = @intFromEnum(info.data[inst].ty_op.operand.toIndex() orelse return null); // a constant
            returned = !returned;
        },
        .call, .call_always_tail, .call_never_tail, .call_never_inline, .block, .dbg_inline_block => return .{ .inst = inst, .returned = returned },
        else => return null, // another condition
    };
    return null; // unit tests can leave instructions out
}

/// The slice that has no elements in this branch, or the variable with it, e.g. for `if (slice.len == 0)`.
fn emptySlice(info: *const FnInfo, condition: Ref, is_true_branch: bool) ?u32 {
    if (info.zcu == null) return null; // unit tests have no types
    const inst: u32 = @intFromEnum(condition.toIndex() orelse return null); // a constant
    if (inst >= info.tags.len) return null;
    const is_empty_if_true = switch (info.tags[inst]) {
        .cmp_eq => true,
        .cmp_neq, .cmp_lt, .cmp_gt => false,
        else => return null, // checks something else
    };
    if (is_empty_if_true != is_true_branch) return null;
    const compared = info.data[inst].bin_op;
    const length = if (info.tags[inst] == .cmp_lt) compared.rhs else compared.lhs; // `0 < slice.len`
    const other = if (info.tags[inst] == .cmp_lt) compared.lhs else compared.rhs;
    if (constantIndex(info, other) != 0) return null;
    const length_inst = counted_loops.strip(info.tags, info.data, length) orelse return null; // a constant
    switch (info.tags[length_inst]) {
        .slice_len => return @intFromEnum(info.data[length_inst].ty_op.operand.toIndex() orelse return null), // a constant
        .load => {
            const pointer: u32 = @intFromEnum(info.data[length_inst].ty_op.operand.toIndex() orelse return null); // a constant
            if (info.tags[pointer] != .ptr_slice_len_ptr) return null;
            var variable: u32 = @intFromEnum(info.data[pointer].ty_op.operand.toIndex() orelse return null); // a constant
            if (info.tags[variable] == .ptr_cast) variable = @intFromEnum(info.data[variable].ty_op.operand.toIndex() orelse return null); // a constant
            return if (info.tags[variable] == .alloc and isSetOnce(info, variable)) variable else null;
        },
        else => return null, // another number
    }
}

/// Whether a variable keeps the first value that is stored in it. `ptr_cast` to a pointer to const is how Zig uses the
/// copy of an argument.
fn isSetOnce(info: *const FnInfo, variable: u32) bool {
    const ref = @as(Air.Inst.Index, @enumFromInt(variable)).toRef();
    if (counted_loops.isUsedInExtra(info.tags, info.data, info.extra, ref)) return false;
    var stores: u32 = 0;
    for (info.tags, info.data, 0..) |tag, *datum, i| {
        if (!counted_loops.isUsedInData(tag, datum, ref)) continue;
        switch (tag) {
            .load, .dbg_var_ptr => {},
            .ptr_slice_len_ptr, .ptr_slice_ptr_ptr => if (!isOnlyLoaded(info, i)) return false,
            .store, .store_safe => {
                if (datum.bin_op.lhs != ref) return false; // its address is stored
                stores += 1;
            },
            .ptr_cast => {
                const key = info.ip.indexToKey(datum.ty_op.ty.toIntern());
                if (key != .ptr_type or !key.ptr_type.flags.is_const) return false;
            },
            else => return false, // can change it
        }
    }
    return stores == 1;
}

/// Whether nothing can be written through this pointer, because it is used for loads only.
fn isOnlyLoaded(info: *const FnInfo, pointer: usize) bool {
    const ref = @as(Air.Inst.Index, @enumFromInt(pointer)).toRef();
    if (counted_loops.isUsedInExtra(info.tags, info.data, info.extra, ref)) return false;
    for (info.tags, info.data) |tag, *datum| {
        if (tag != .load and counted_loops.isUsedInData(tag, datum, ref)) return false;
    }
    return true;
}

/// Generate payload for .arg tag.
///
/// zir_param_index is the original ZIR parameter index, which may have gaps when
/// comptime parameters are present (they don't become runtime args but keep their
/// ZIR indices). For example, a function with 4 ZIR params where param 1 is comptime
/// would have zir_param_index values of 0, 2, 3 for its 3 runtime .arg tags.
///
/// We use zir_param_index for name lookup (param_names is indexed by ZIR index),
/// but arg_counter for the argN reference (sequential: arg0, arg1, arg2).
///
/// arg_counter is optional to support unit tests that test single tags in isolation
/// without needing to set up a counter. When null, falls back to zir_param_index
/// (works for tests since they typically use index 0).
fn payloadArg(info: *const FnInfo, datum: Data, arg_counter: ?*u32) []const u8 {
    const zir_param_index = datum.arg.zir_param_index;
    const name = if (zir_param_index < info.param_names.len) info.param_names[zir_param_index] else "";
    const name_id = registerName(info.name_map, name);
    const arg_index = if (arg_counter) |counter| blk: {
        const idx = counter.*;
        counter.* += 1;
        break :blk idx;
    } else zir_param_index;
    // Use args[N] to access the argument from the unified args slice
    return clr_allocator.allocPrint(info.arena, ".{{ .value = args[{d}], .name_id = {d} }}", .{ arg_index, name_id }, null);
}

fn payloadDbgStmt(info: *const FnInfo, datum: Data) []const u8 {
    return clr_allocator.allocPrint(info.arena, ".{{ .line = {d}, .column = {d} }}", .{
        datum.dbg_stmt.line,
        datum.dbg_stmt.column,
    }, null);
}

/// The type of an optional constant that is null, or null for every other constant.
fn nullTypeString(info: *const FnInfo, value: InternPool.Index) ?[]const u8 {
    const ty = info.ip.typeOf(value);
    if (isWellKnownType(ty)) return null;
    const type_key = info.ip.indexToKey(ty);
    if (type_key != .opt_type) return null;
    const value_key = info.ip.indexToKey(value);
    // It can also be undefined
    if (value_key != .opt or value_key.opt.val != .none) return null;
    const child_str = typeToString(null, null, info.arena, info.ip, type_key.opt_type);
    return clr_allocator.allocPrint(info.arena, ".{{ .null = .{{ .to = &{s} }} }}", .{child_str}, null);
}

/// Convert an AIR Ref to a Src union string.
/// Handles .inst (runtime instruction), .interned (globals and comptime), and .fnptr (function pointers).
fn srcString(info: *const FnInfo, ref: Ref) []const u8 {
    const arena = info.arena;
    const ip = info.ip;
    // Check for .none first (void/no value)
    if (ref == .none) {
        return ".{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }";
    }
    if (ref.toIndex()) |idx| {
        // Runtime value from instruction
        return clr_allocator.allocPrint(arena, ".{{ .inst = {d} }}", .{@intFromEnum(idx)}, null);
    }
    if (ref.toInterned()) |interned_idx| {
        const ip_idx: u32 = @intFromEnum(interned_idx);

        // Check for null value first (untyped null)
        if (interned_idx == .null_value) {
            // Untyped null - we don't know the optional type
            return clr_allocator.allocPrint(arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = .{{ .unimplemented = {{}} }} }} }}", .{ip_idx}, null);
        }

        // Try to register as global (side effect: adds to global_map if applicable)
        // We call these for their side effects, not their return values
        registerAddress(info, interned_idx);

        // Determine type string for this interned value
        const ty = ip.typeOf(interned_idx);
        const type_str = blk: {
            if (!isWellKnownType(ty)) {
                const type_key = ip.indexToKey(ty);

                if (nullTypeString(info, interned_idx)) |null_str| break :blk null_str;

                // Check for Allocator struct value - emit .allocator type with type_id
                if (isAllocatorType(ip, ty)) {
                    const alloc_info = extractAllocatorTypeFromInterned(ip, interned_idx);
                    // Register name for error messages if we have name_map access
                    if (info.name_map.get(alloc_info.id) == null) {
                        info.name_map.put(arena, alloc_info.id, alloc_info.name) catch {};
                    }
                    // Register allocator for identity tracking (mismatch detection)
                    // Use global allocator since registerGlobal stores the string
                    const alloc_type_str = clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .allocator = .{{ .type_id = {d} }} }}", .{alloc_info.id}, null);
                    _ = clr.registerGlobal(@intFromEnum(interned_idx), alloc_type_str, null, .{ .scalar = {} });
                    break :blk alloc_type_str;
                }

                // Check for aggregate value (struct) with field-level undefined
                if (type_key == .struct_type) {
                    const val_key = ip.indexToKey(interned_idx);
                    if (val_key == .aggregate) {
                        const agg = val_key.aggregate;
                        break :blk aggregateValueToString(arena, ip, ty, agg);
                    }
                }

                // Function pointer constant - use fnptr variant (separate from interned)
                if (type_key == .ptr_type and ip.indexToKey(type_key.ptr_type.child) == .func_type) {
                    if (extractFunctionFromPointer(ip, interned_idx)) |func_idx| {
                        // Add to call targets so the function is included in tree shaking
                        const func_type = ip.indexToKey(func_idx).func;
                        const func_type_key = ip.indexToKey(func_type.ty);
                        const arity: u32 = if (func_type_key == .func_type)
                            @intCast(func_type_key.func_type.param_types.len)
                        else
                            0;
                        info.call_targets.append(clr_allocator.allocator(), .{
                            .index = @intFromEnum(func_idx),
                            .arity = arity,
                            .fqn = getFunctionFqn(ip, func_idx),
                        }) catch {};
                        return clr_allocator.allocPrint(arena, ".{{ .fnptr = &.{{ &fn_{d} }} }}", .{@intFromEnum(func_idx)}, null);
                    }
                    // Couldn't extract function - return empty fnptr
                    return ".{ .fnptr = &.{} }";
                }
            }
            // Default: use type string
            var visited: VisitedTypes = .{};
            break :blk constantTypeString(arena, ip, ty, interned_idx, &visited);
        };

        const active_union_field_str = if (activeUnionFieldIndex(ip, interned_idx)) |field_index|
            clr_allocator.allocPrint(arena, ", .active_union_field = {d}", .{field_index}, null)
        else
            "";
        const value_str = valueString(arena, ip, interned_idx);
        return clr_allocator.allocPrint(arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = {s}{s}{s} }} }}", .{ ip_idx, type_str, active_union_field_str, value_str }, null);
    }
    // Fallback - shouldn't normally happen
    return ".{ .interned = .{ .ip_idx = 0, .ty = .{ .unimplemented = {} } } }";
}

/// The `value` of an `Interned`, if it has one.
fn valueString(arena: std.mem.Allocator, ip: *const InternPool, index: InternPool.Index) []const u8 {
    const value = intValue(ip, index) orelse return ""; // lib/ takes it for unknown
    return clr_allocator.allocPrint(arena, ", .value = {d}", .{value}, null);
}

/// The value of a constant integer or boolean, if lib/ can track it.
pub fn intValue(ip: *const InternPool, index: InternPool.Index) ?i64 {
    if (index == .bool_false) return 0;
    if (index == .bool_true) return 1;
    // Unit tests have no pool for others
    const key = if (@intFromEnum(index) < InternPool.static_len) InternPool.static_keys[@intFromEnum(index)] else ip.indexToKey(index);
    if (key != .int) return null; // e.g. undefined
    return switch (key.int.storage) {
        .u64 => |value| std.math.cast(i64, value),
        .i64 => |value| value,
        .big_int => null, // too large
    };
}

fn activeUnionFieldIndex(ip: *const InternPool, interned_idx: InternPool.Index) ?usize {
    const ty = ip.typeOf(interned_idx);
    if (ip.indexToKey(ty) != .union_type) return null;

    const val_key = ip.indexToKey(interned_idx);
    if (val_key != .un) return null;
    const un = val_key.un;
    if (un.tag == .none) return null;

    const tag_key = ip.indexToKey(un.tag);
    if (tag_key != .enum_tag) return null;
    const int_key = ip.indexToKey(tag_key.enum_tag.int);
    if (int_key != .int) return null;
    return @intCast(int_key.int.storage.u64);
}

/// Register the global that a constant refers to, if it is an address in one.
fn registerAddress(info: *const FnInfo, interned_idx: InternPool.Index) void {
    if (!info.with_extern) {
        if (externNavOf(info.ip, interned_idx)) |nav_idx| return clr.registerExternAddress(@intFromEnum(interned_idx), @intFromEnum(nav_idx));
    }
    if (tryFieldPtrRef(info, interned_idx) != null) return;
    if (tryGlobalRef(info, interned_idx) != null) return;
    tryGlobalPart(info, interned_idx);
}

fn isExternVariable(ip: *const InternPool, value: InternPool.Index) bool {
    if (value == .none) return false; // only its type is known
    const key = ip.indexToKey(value);
    return key == .@"extern" and ip.indexToKey(key.@"extern".ty) != .func_type;
}

/// The variable of C code that a constant address leads to.
fn externNavOf(ip: *const InternPool, interned_idx: InternPool.Index) ?InternPool.Nav.Index {
    const pointer = switch (ip.indexToKey(interned_idx)) {
        .ptr => |pointer| pointer,
        .slice => |slice| return externNavOf(ip, slice.ptr),
        else => return null, // not an address
    };
    return switch (pointer.base_addr) {
        .nav => |nav_idx| if (isExternVariable(ip, (ip.getNav(nav_idx).resolved orelse return null).value)) nav_idx else null, // compile error
        .field => |field| externNavOf(ip, field.base),
        else => null, // e.g. the payload of an optional
    };
}

/// Link the addresses of C variables that functions use to these variables. Runs after all functions are generated.
pub fn linkExternAddresses(zcu: *const compiler.Zcu, addresses: []const u32) void {
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    var field_map: FieldHashMap = .empty;
    const info: FnInfo = .{
        .arena = clr_allocator.allocator(),
        .name_map = &name_map,
        .field_map = &field_map,
        .ip = &zcu.intern_pool,
        .tags = &.{},
        .data = &.{},
        .extra = &.{},
        .param_names = &.{},
        .root_name = zcu.root_mod.fully_qualified_name,
        .zcu = zcu,
        .with_extern = true,
    };
    for (addresses) |address| registerAddress(&info, @enumFromInt(address));
}

/// A place in a global that a constant address leads to.
const Place = struct {
    nav_idx: InternPool.Nav.Index,
    /// Leads to a value of type `ty`
    path: std.ArrayListUnmanaged(clr.PartStep) = .empty,
    ty: InternPool.Index,
    /// How many bytes after the start of that value the place is
    offset: u64,
};

/// Register constant addresses of elements like `&slots[3]`, of parts that are nested deeper, and
/// constant slices like `slots[1..3]`.
fn tryGlobalPart(info: *const FnInfo, interned_idx: InternPool.Index) void {
    const ip = info.ip;
    if (info.zcu == null) return; // unit tests don't know the sizes of types
    var len: ?u64 = null;
    const pointer = switch (ip.indexToKey(interned_idx)) {
        .ptr => |ptr| ptr,
        .slice => |slice| blk: {
            len = constantInt(ip, slice.len);
            if (len == null or len == 0) return; // an empty slice refers to no elements
            const ptr = ip.indexToKey(slice.ptr);
            break :blk if (ptr == .ptr) ptr.ptr else return; // undefined
        },
        else => return,
    };
    const pointer_type = ip.indexToKey(pointer.ty).ptr_type;
    if (pointer_type.packed_offset.host_size != 0) return; // bits of a packed struct
    const child = pointer_type.child;
    const place = globalPlace(info, pointer) orelse return;

    if (pointer_type.flags.size == .one) {
        var exact = place;
        exact.path = place.path.clone(info.arena) catch @panic("out of memory");
        while (exact.offset != 0 or exact.ty != child) {
            if (!stepInto(info, &exact)) break;
        } else return registerPart(interned_idx, exact, null);
    }

    // A slice, a many-pointer, or a pointer to an array that is only a part of another array
    var element = child;
    if (pointer_type.flags.size == .one) {
        const child_key = ip.indexToKey(child);
        if (child_key != .array_type) return; // the memory is used as another type
        element = child_key.array_type.child;
        len = child_key.array_type.len;
        if (len == 0) return;
    }
    var array = place;
    while (true) {
        const key = ip.indexToKey(array.ty);
        if (key == .array_type and key.array_type.child == element) {
            const size = AirType.fromInterned(element).abiSize(info.zcu.?);
            if (size == 0) return; // there is no memory
            if (array.offset % size == 0) {
                const first = array.offset / size;
                registerPart(interned_idx, array, .{ .first = first, .len = len, .array_len = key.array_type.len });
                const merged = info.merged_slices orelse return; // only null in unit tests
                if (elementContent(ip, element, 0) != .pointers) return; // has no separate elements
                // An index into the slice counts from another element, or the sample isn't one of the slice
                if (first != 0 or (len != key.array_type.len and isSampledArray(ip, key.array_type))) {
                    merged.append(info.arena, @intFromEnum(interned_idx)) catch @panic("out of memory");
                }
                return;
            }
        }
        if (!stepInto(info, &array)) return; // the memory is used as another type
    }
}

/// Register what each global pointer or slice starts with. That can be a global that no function refers
/// to. Runs after all functions are generated, because their initial values are known by then.
pub fn linkInitialValues(zcu: *const compiler.Zcu) void {
    const allocator = clr_allocator.allocator();
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    var field_map: FieldHashMap = .empty;
    var merged_slices: std.ArrayListUnmanaged(u32) = .empty;
    const info: FnInfo = .{
        .arena = allocator,
        .name_map = &name_map,
        .field_map = &field_map,
        .ip = &zcu.intern_pool,
        .tags = &.{},
        .data = &.{},
        .extra = &.{},
        .param_names = &.{},
        .root_name = zcu.root_mod.fully_qualified_name,
        .zcu = zcu,
        .merged_slices = &merged_slices,
    };

    var navs = clr.usedGlobals(allocator);
    var i: usize = 0;
    while (i < navs.count()) : (i += 1) { // the loop adds more
        const nav_idx = navs.keys()[i];
        const resolved = info.ip.getNav(@enumFromInt(nav_idx)).resolved orelse continue; // declared elsewhere
        const value = resolved.value;
        if (value == .none) continue; // declared elsewhere
        switch (info.ip.indexToKey(value)) {
            .ptr, .slice => {},
            else => {
                var walk: NestedValues = .{ .info = &info, .nav_idx = nav_idx, .navs = &navs };
                walk.visit(value);
                continue;
            },
        }
        merged_slices.clearRetainingCapacity();
        tryGlobalPart(&info, value);
        const target_nav = clr.globalOfPart(@intFromEnum(value)) orelse continue; // e.g. a constant or a function
        clr.registerGlobalTarget(nav_idx, @intFromEnum(value), merged_slices.items.len != 0);
        navs.put(allocator, target_nav, {}) catch @panic("out of memory");
    }
}

/// Registers the pointers and optionals inside of the initial value of a global.
const NestedValues = struct {
    info: *const FnInfo,
    nav_idx: u32,
    /// The globals that they point to are added here
    navs: *std.AutoArrayHashMapUnmanaged(u32, void),
    path: std.ArrayListUnmanaged(clr.PartStep) = .empty,
    /// What is registered already. A long array would repeat it for elements that share an entity.
    registered: std.StringHashMapUnmanaged(void) = .empty,
    /// How many optionals at the same path the value is in
    optional_depth: usize = 0,

    fn visit(self: *@This(), value: InternPool.Index) void {
        const ip = self.info.ip;
        switch (ip.indexToKey(value)) {
            .ptr => |ptr| {
                const child = ip.indexToKey(ptr.ty).ptr_type.child;
                if (ip.indexToKey(child) == .func_type) return; // functions aren't tracked
                self.register(value);
            },
            .slice => self.register(value),
            // These have no step of their own
            .opt => |opt| {
                self.registerOptional(opt.val == .none);
                if (opt.val == .none) return;
                self.optional_depth += 1;
                defer self.optional_depth -= 1;
                self.visit(opt.val);
            },
            .error_union => |error_union| switch (error_union.val) {
                .payload => |inner| self.visit(inner),
                .err_name => {},
            },
            .aggregate => |aggregate| self.visitParts(aggregate),
            else => {}, // has no pointers, or is a union, whose payload isn't linked
        }
    }

    fn visitParts(self: *@This(), aggregate: InternPool.Key.Aggregate) void {
        const ip = self.info.ip;
        if (aggregate.storage == .bytes) return; // no pointers
        switch (ip.indexToKey(aggregate.ty)) {
            .struct_type => {
                // The analyzer has other descriptions of these
                if (isAllocatorType(ip, aggregate.ty) or isHashMapType(ip, aggregate.ty)) return;
                const loaded = ip.loadStructType(aggregate.ty);
                if (loaded.layout == .@"packed") return; // no addresses that are tracked
                for (0..loaded.field_types.len) |i| self.visitPart(.{ .field = i }, aggregate, i);
            },
            .tuple_type => |tuple| for (0..tuple.types.len) |i| self.visitPart(.{ .field = i }, aggregate, i),
            .array_type => |array| {
                if (elementContent(ip, array.child, 0) == .plain) return; // no pointers
                // The other elements of a long array share an entity
                const is_long = array.len > max_array_elements;
                const is_repeated = aggregate.storage == .repeated_elem;
                const count: usize = @intCast(if (is_long and is_repeated) sample_len else array.len);
                for (0..count) |i| {
                    self.visitPart(.{ .element = if (is_long) @min(i, sample_len - 1) else i }, aggregate, i);
                }
            },
            else => {}, // vectors
        }
    }

    fn visitPart(self: *@This(), step: clr.PartStep, aggregate: InternPool.Key.Aggregate, index: usize) void {
        self.path.append(self.info.arena, step) catch @panic("out of memory");
        defer _ = self.path.pop();
        const outer_depth = self.optional_depth;
        self.optional_depth = 0;
        defer self.optional_depth = outer_depth;
        self.visit(switch (aggregate.storage) {
            .elems => |elems| elems[index],
            .repeated_elem => |elem| elem,
            .bytes => unreachable, // visitParts skips them
        });
    }

    fn register(self: *@This(), value: InternPool.Index) void {
        const merged_slices = self.info.merged_slices.?; // set by linkInitialValues
        merged_slices.clearRetainingCapacity();
        tryGlobalPart(self.info, value);
        const ip_idx: u32 = @intFromEnum(value);
        const target_nav = clr.globalOfPart(ip_idx);

        const arena = self.info.arena;
        const target: clr.NestedTarget = .{
            .path = arena.dupe(clr.PartStep, self.path.items) catch @panic("out of memory"),
            .ip_idx = if (target_nav != null) ip_idx else null, // e.g. a constant
            .merge = target_nav != null and merged_slices.items.len != 0,
        };
        if (!self.isNew(formatNestedTarget(target))) return;
        clr.registerNestedTarget(self.nav_idx, target);
        if (target_nav) |nav_idx| self.navs.put(arena, nav_idx, {}) catch @panic("out of memory");
    }

    fn registerOptional(self: *@This(), is_null: bool) void {
        const optional: clr.NestedOptional = .{
            .path = self.info.arena.dupe(clr.PartStep, self.path.items) catch @panic("out of memory"),
            .depth = self.optional_depth,
            .is_null = is_null,
        };
        if (self.isNew(formatNestedOptional(optional))) clr.registerNestedOptional(self.nav_idx, optional);
    }

    fn isNew(self: *@This(), formatted: []const u8) bool {
        return !(self.registered.getOrPut(self.info.arena, formatted) catch @panic("out of memory")).found_existing;
    }
};

/// Format: .{ .path = &.{ .{ .field = 1 } }, .target = 123 }
fn formatNestedTarget(target: clr.NestedTarget) []const u8 {
    const allocator = clr_allocator.allocator();
    const path = formatPath(target.path);
    const merge = if (target.merge) ", .merge = true" else "";
    const ip_idx = target.ip_idx orelse {
        return clr_allocator.allocPrint(allocator, ".{{ .path = {s}, .target = null{s} }}", .{ path, merge }, null);
    };
    return clr_allocator.allocPrint(allocator, ".{{ .path = {s}, .target = {d}{s} }}", .{ path, ip_idx, merge }, null);
}

/// Format: .{ .path = &.{ .{ .field = 1 } }, .is_null = true }
fn formatNestedOptional(optional: clr.NestedOptional) []const u8 {
    const allocator = clr_allocator.allocator();
    const depth = if (optional.depth == 0) "" else clr_allocator.allocPrint(allocator, ", .depth = {d}", .{optional.depth}, null);
    return clr_allocator.allocPrint(allocator, ".{{ .path = {s}{s}, .is_null = {} }}", .{ formatPath(optional.path), depth, optional.is_null }, null);
}

fn registerPart(interned_idx: InternPool.Index, place: Place, slice: ?clr.GlobalPart.Slice) void {
    clr.registerGlobalPart(@intFromEnum(interned_idx), .{
        .nav_idx = @intFromEnum(place.nav_idx),
        .path = clr_allocator.allocator().dupe(clr.PartStep, place.path.items) catch @panic("out of memory"),
        .slice = slice,
    });
}

/// Where a pointer points to, if that is in a global that is tracked.
fn globalPlace(info: *const FnInfo, pointer: InternPool.Key.Ptr) ?Place {
    const ip = info.ip;
    switch (pointer.base_addr) {
        .nav => |nav_idx| {
            const nav = ip.getNav(nav_idx);
            const resolved = nav.resolved orelse return null; // nothing is known about it
            if (isExternVariable(ip, resolved.value)) {
                if (!info.with_extern) return null; // see linkExternAddresses
            } else {
                if (resolved.@"const") return null; // constants aren't tracked
                if (!isUserGlobal(info.zcu, ip, nav_idx, info.root_name)) return null; // only user globals are
            }
            return .{ .nav_idx = nav_idx, .ty = resolved.type, .offset = pointer.byte_offset };
        },
        .field => |field| {
            const base_key = ip.indexToKey(field.base);
            if (base_key != .ptr) return null; // not an address
            var place = globalPlace(info, base_key.ptr) orelse return null;
            const container = ip.indexToKey(base_key.ptr.ty).ptr_type.child;
            const index: usize = @intCast(field.index);
            const field_type = switch (ip.indexToKey(container)) {
                .struct_type => ip.loadStructType(container).field_types.get(ip)[index],
                .tuple_type => |tuple| tuple.types.get(ip)[index],
                else => return null, // a union or slice
            };
            while (place.offset != 0 or place.ty != container) {
                if (!stepInto(info, &place)) return null;
            }
            place.path.append(info.arena, .{ .field = index }) catch @panic("out of memory");
            place.ty = field_type;
            place.offset = pointer.byte_offset;
            return place;
        },
        else => return null, // e.g. the payload of an optional
    }
}

/// Continue with the element or field at the offset. False if there is none.
fn stepInto(info: *const FnInfo, place: *Place) bool {
    const ip = info.ip;
    switch (ip.indexToKey(place.ty)) {
        .array_type => |array| {
            const size = AirType.fromInterned(array.child).abiSize(info.zcu.?);
            if (size == 0 or place.offset / size >= array.len) return false; // no memory, or the end
            place.path.append(info.arena, .{ .element = @intCast(place.offset / size) }) catch @panic("out of memory");
            place.offset %= size;
            place.ty = array.child;
            return true;
        },
        .struct_type => {
            const struct_type = ip.loadStructType(place.ty);
            // The compiler refers to the fields of other structs by index
            if (struct_type.layout != .@"extern") return false;
            var found: ?usize = null;
            const offsets = struct_type.field_offsets.get(ip);
            for (offsets, 0..) |offset, i| {
                if (offset <= place.offset) found = i;
            }
            const index = found orelse return false; // has no fields
            place.path.append(info.arena, .{ .field = index }) catch @panic("out of memory");
            place.offset -= offsets[index];
            place.ty = struct_type.field_types.get(ip)[index];
            return true;
        },
        else => return false,
    }
}

/// Whether a global belongs to the program, in any of its files and modules, and not to the standard library.
pub fn isUserGlobal(maybe_zcu: ?*const compiler.Zcu, ip: *const InternPool, nav_idx: InternPool.Nav.Index, root_name: []const u8) bool {
    const nav = ip.getNav(nav_idx);
    const zcu = maybe_zcu orelse return std.mem.startsWith(u8, nav.fqn.toSlice(ip), root_name); // unit tests have no files
    return zcu.fileByIndex(nav.srcInst(ip).resolveFile(ip)).mod != zcu.std_mod;
}

/// Check if an interned value is a pointer to a user global variable.
/// If so, register it and return the source string; otherwise return null.
fn tryGlobalRef(info: *const FnInfo, interned_idx: InternPool.Index) ?[]const u8 {
    const ip = info.ip;
    const val_key = ip.indexToKey(interned_idx);

    // The value can be stored as .ptr (with nav metadata) or as .int (raw address)
    // For .int values, we can't determine the nav - these are comptime-computed addresses
    // that will be handled as int_const (and marked as global memory at runtime)
    const ptr: InternPool.Key.Ptr = switch (val_key) {
        .ptr => |p| p,
        else => return null,
    };

    // Check if the pointer has a nav base address (i.e., it's a global variable)
    if (ptr.base_addr != .nav) return null;
    const nav_idx = ptr.base_addr.nav;

    // Get the nav to check if it's a user global
    const nav = ip.getNav(nav_idx);

    // Check if pointee is an allocator type - these need identity tracking for mismatch detection
    const resolved = nav.resolved orelse return null;
    const nav_type = resolved.type;
    const is_allocator = isAllocatorType(ip, nav_type);

    // Only track user globals (starts with root module name), unless it's an allocator
    const is_extern = info.with_extern and isExternVariable(ip, resolved.value);
    if (!is_allocator and !is_extern and !isUserGlobal(info.zcu, ip, nav_idx, info.root_name)) return null;

    // Check if it's a mutable variable (not a constant)
    // Constants are always defined, so we only track mutable vars - unless it's an allocator
    if (!is_allocator and !is_extern and resolved.@"const") return null; // Skip constants (but not allocators)

    // Skip field pointers - these should be handled by tryFieldPtrRef
    // A field pointer has non-zero byte_offset OR points to a different type than the nav's type
    if (ptr.byte_offset != 0) return null;
    const ptr_type_key = ip.indexToKey(ptr.ty);
    if (ptr_type_key == .ptr_type) {
        const pointee_type = ptr_type_key.ptr_type.child;
        if (pointee_type != nav_type) return null; // Field pointer, not struct pointer
    }

    const ip_idx: u32 = @intFromEnum(interned_idx);
    const nav_idx_raw: u32 = @intFromEnum(nav_idx);
    clr.registerGlobalNavAlias(ip_idx, nav_idx_raw);

    // For a variable, the resolved value is its initializer
    const init_val = resolved.value;
    if (init_val == .none) return null; // Only the type is resolved so far

    const is_undefined = ip.isUndef(init_val);

    // Check if global is a null-initialized optional
    const is_null = switch (ip.indexToKey(init_val)) {
        .opt => |opt| opt.val == .none,
        else => false,
    };

    // Get the pointee type (what the pointer points to)
    const ptr_type = ip.indexToKey(ptr.ty);
    const pointee_type = if (ptr_type == .ptr_type) ptr_type.ptr_type.child else .none;
    const inner_type_str = if (pointee_type != .none)
        typeToString(info.name_map, info.field_map, info.arena, ip, pointee_type)
    else
        ".{ .unimplemented = {} }";

    // Wrap in .undefined or .null if global is undefined/null (consistent with store approach)
    // Use global allocator (not arena) because this string must persist until epilogue runs
    const type_str = if (is_undefined)
        clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .undefined = .{{ .to = &{s} }} }}", .{inner_type_str}, null)
    else if (is_null) blk: {
        // For null optionals, .null wraps the INNER type (payload), not the optional itself
        // Extract the optional's child type to avoid double-optional structure
        const opt_child_type = if (pointee_type != .none) opt_blk: {
            const pointee_key = ip.indexToKey(pointee_type);
            // opt_type IS the child type (not a struct with .child field)
            break :opt_blk if (pointee_key == .opt_type) pointee_key.opt_type else pointee_type;
        } else pointee_type;
        const opt_inner_str = if (opt_child_type != .none)
            typeToString(info.name_map, info.field_map, info.arena, ip, opt_child_type)
        else
            ".{ .unimplemented = {} }";
        break :blk clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .null = .{{ .to = &{s} }} }}", .{opt_inner_str}, null);
    } else clr_allocator.allocator().dupe(u8, inner_type_str) catch inner_type_str;

    // If it's a null optional, mark it as .@"null"
    // For struct globals, struct_fields will be populated when field pointers are registered
    // linkInitialValues links a pointer to another global
    const children: clr.ChildInfo = if (is_null) .{ .null = {} } else .{ .scalar = {} };

    // Extract type_id for struct/union pointees (used for field name lookup)
    const type_id: ?u32 = if (pointee_type != .none) blk: {
        const pointee_key = ip.indexToKey(pointee_type);
        if (pointee_key == .struct_type or pointee_key == .union_type) {
            break :blk @intFromEnum(pointee_type);
        }
        break :blk null;
    } else null;

    // Register this global using IP index (the interned pointer value)
    // Also register nav→ip mapping for struct field pointer lookups
    _ = clr.registerGlobalWithNav(ip_idx, nav_idx_raw, type_str, type_id, children);

    // Return just the IP index number as a string
    // Using global allocator instead of arena to avoid potential DLL boundary issues
    return clr_allocator.allocPrint(clr_allocator.allocator(), "{d}", .{ip_idx}, null);
}

/// The initial value of a struct's field, or `.none` if it isn't known.
fn fieldInitialValue(ip: *const InternPool, struct_val: InternPool.Index, field_index: usize) InternPool.Index {
    if (struct_val == .none or ip.isUndef(struct_val)) return struct_val;
    return switch (ip.indexToKey(struct_val)) {
        .aggregate => |agg| switch (agg.storage) {
            .elems => |elems| elems[field_index],
            .repeated_elem => |elem| elem,
            .bytes => .none, // only used for arrays
        },
        else => .none,
    };
}

/// The type of a global or one of its fields, marked with what its initial value leaves undefined.
/// The string is allocated with the global allocator, because it is used after the function is generated.
fn initializedTypeString(info: *const FnInfo, ty: InternPool.Index, init_val: InternPool.Index) []const u8 {
    const allocator = clr_allocator.allocator();
    const type_str = typeToString(info.name_map, info.field_map, allocator, info.ip, ty);
    if (init_val == .none) return type_str;
    if (info.ip.isUndef(init_val)) {
        return clr_allocator.allocPrint(allocator, ".{{ .undefined = .{{ .to = &{s} }} }}", .{type_str}, null);
    }
    return switch (info.ip.indexToKey(init_val)) {
        .aggregate, .slice => typeToStringForGlobalWithInit(allocator, info.ip, ty, init_val),
        else => type_str,
    };
}

/// Check if an interned value is a pointer to a field of a user global struct.
/// This handles comptime-computed field addresses like `&global_struct.field`.
/// Returns the IP index string for int_var if it's a field pointer; otherwise returns null.
fn tryFieldPtrRef(info: *const FnInfo, interned_idx: InternPool.Index) ?[]const u8 {
    const ip = info.ip;
    // Use volatile read to prevent DLL optimization issues with extern union access
    const val_key = ip.indexToKey(interned_idx);

    // Check if this is a pointer type
    switch (val_key) {
        .ptr => {},
        else => return null,
    }

    const ptr = val_key.ptr;

    // For field pointers, base_addr is .field which contains the base struct pointer
    // We need to follow this chain to find the nav
    var nav_idx: InternPool.Nav.Index = undefined;
    var field_index: u32 = undefined;

    // For field pointers, we need to track both the parent struct pointer AND the field pointer
    var parent_ptr_ip_idx: ?InternPool.Index = null;

    switch (ptr.base_addr) {
        .field => |field_info| {
            // This is a field pointer - base is a pointer to the struct
            field_index = @intCast(field_info.index);
            // The base is the parent struct pointer - remember it for registration
            parent_ptr_ip_idx = field_info.base;

            // Get the base pointer (pointer to the struct)
            const base_ptr_key = ip.indexToKey(field_info.base);
            switch (base_ptr_key) {
                .ptr => {
                    // The base pointer should have nav as its base_addr
                    switch (base_ptr_key.ptr.base_addr) {
                        .nav => |nav| {
                            // A struct inside of another one, or in an array. tryGlobalPart handles these.
                            if (base_ptr_key.ptr.byte_offset != 0) return null;
                            if (ip.indexToKey(base_ptr_key.ptr.ty).ptr_type.child != ip.getNav(nav).resolved.?.type) return null;
                            nav_idx = nav;
                        },
                        else => return null, // Base isn't a nav-based pointer
                    }
                },
                else => return null, // Base isn't a pointer
            }
        },
        .nav => {
            // Direct nav pointer with non-zero byte offset could also be a field pointer
            // But for first field (offset 0), we need to check type difference
            nav_idx = ptr.base_addr.nav;
            if (ptr.byte_offset == 0) {
                // Could be &global (not field) - need to check types
                const nav = ip.getNav(nav_idx);
                const container_type = nav.resolved.?.type;
                const pointer_type = ip.typeOf(interned_idx);
                const pointer_key = ip.indexToKey(pointer_type);
                if (pointer_key == .ptr_type) {
                    const pointee_type = pointer_key.ptr_type.child;
                    if (pointee_type == container_type) {
                        // This is &global, not &global.field - not a field pointer
                        return null;
                    }
                }
            }
            // For nav-based pointers with byte_offset, find field by offset
            const nav = ip.getNav(nav_idx);
            const container_type = nav.resolved.?.type;
            const container_key = ip.indexToKey(container_type);
            if (container_key != .struct_type) return null;
            const struct_type = ip.loadStructType(container_type);
            const offsets = struct_type.field_offsets.get(ip);
            var found_field: ?u32 = null;
            for (offsets, 0..) |offset, i| {
                if (offset == ptr.byte_offset) {
                    found_field = @intCast(i);
                    break;
                }
            }
            field_index = found_field orelse return null;
        },
        else => return null, // Not a nav-based or field-based pointer
    }

    // Get the nav to check if it's a user global
    const nav = ip.getNav(nav_idx);

    // Only track user globals (starts with root module name), and variables of C code if they are wanted
    const is_extern = info.with_extern and isExternVariable(ip, nav.resolved.?.value);
    if (!is_extern and !isUserGlobal(info.zcu, ip, nav_idx, info.root_name)) return null;

    // Get the type of the container (the global's type)
    const container_type = nav.resolved.?.type;
    const container_key = ip.indexToKey(container_type);

    // Must be a struct type
    if (container_key != .struct_type) return null;

    // Load the struct type to get field types
    const struct_type = ip.loadStructType(container_type);
    const field_types = struct_type.field_types.get(ip);
    const num_fields = field_types.len;

    // The address can also be that of a part of the field, which tryGlobalPart handles
    const address_type = ip.indexToKey(ptr.ty).ptr_type;
    if (address_type.flags.size != .one or address_type.child != field_types[field_index]) return null;
    if (ptr.base_addr == .field and ptr.byte_offset != 0) return null;

    // For a variable, the resolved value is its initializer. It says which fields start undefined.
    const init_val = nav.resolved.?.value;

    // Ensure parent struct pointer is registered first (needed for struct_fields linkage)
    // This is necessary when &global.field is used without ever referencing &global directly
    if (parent_ptr_ip_idx) |parent_ip| {
        const parent_ip_idx_raw: u32 = @intFromEnum(parent_ip);
        // GlobalDef.ty is the POINTEE type, not pointer type
        // For struct globals, this is the struct type (with .id for type_id)
        // Use global allocator since this string persists until epilogue
        const parent_type_str = initializedTypeString(info, container_type, init_val);
        const children: clr.ChildInfo = .{ .scalar = {} }; // Will be updated to struct_fields by registerFieldPointer
        const parent_type_id: u32 = @intFromEnum(container_type);
        _ = clr.registerGlobalWithNav(parent_ip_idx_raw, @intFromEnum(nav_idx), parent_type_str, parent_type_id, children);
    }

    // Get the field type for the Src
    const field_type = field_types[field_index];
    // GlobalDef.ty is the POINTEE type - for field pointers, this is the field's type (e.g., i32)
    // Use global allocator since this string persists until epilogue
    const field_type_str = initializedTypeString(info, field_type, fieldInitialValue(ip, init_val, field_index));
    const ip_idx: u32 = @intFromEnum(interned_idx);
    const nav_idx_raw: u32 = @intFromEnum(nav_idx);
    clr.registerFieldPointer(nav_idx_raw, field_index, num_fields, ip_idx, field_type_str);

    // Return int_var with IP index (field pointers are now regular int_var entries)
    return clr_allocator.allocPrint(clr_allocator.allocator(), "{d}", .{ip_idx}, null);
}

/// Convert an AIR Ref to a Src union string with .undefined wrapper.
/// Used when storing undefined values - wraps the type in .undefined.
fn srcStringUndef(arena: std.mem.Allocator, ip: *const InternPool, ref: Ref) []const u8 {
    // For undefined stores, we wrap the type in .undefined
    if (ref.toInterned()) |interned_idx| {
        const ip_idx: u32 = @intFromEnum(interned_idx);
        const ty = ip.typeOf(interned_idx);
        const type_str = typeToString(null, null, arena, ip, ty);
        return clr_allocator.allocPrint(arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = .{{ .undefined = .{{ .to = &{s} }} }} }} }}", .{ ip_idx, type_str }, null);
    }
    // Fallback - shouldn't happen for undefined stores
    return ".{ .interned = .{ .ip_idx = 0, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } }";
}

/// Check if a type index is a well-known type (doesn't require InternPool lookup).
fn isWellKnownType(ty: InternPool.Index) bool {
    return switch (ty) {
        .void_type, .noreturn_type, .none => true,
        .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .usize_type => true,
        .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .isize_type => true,
        .f16_type, .f32_type, .f64_type, .f80_type, .f128_type => true,
        .bool_type, .c_char_type, .comptime_int_type, .comptime_float_type => true,
        .undefined_type, .null_type, .anyerror_type, .type_type => true,
        .manyptr_u8_type, .manyptr_const_u8_type, .manyptr_const_u8_sentinel_0_type => true,
        .slice_const_u8_type, .slice_const_u8_sentinel_0_type => true,
        else => false,
    };
}

/// Check if an InternPool index is a well-known VALUE (not type) that shouldn't be looked up in IP.
/// These are values like .undef, .void_value, etc. that may not have valid IP entries in test contexts.
fn isWellKnownIndex(idx: InternPool.Index) bool {
    return switch (idx) {
        .none, .undef, .void_value, .unreachable_value, .null_value => true,
        .zero, .one, .negative_one, .zero_usize, .one_usize => true,
        .zero_u8, .bool_true, .bool_false => true,
        else => isWellKnownType(idx),
    };
}

/// Types already expanded in this description, used to bound recursive and
/// repeatedly nested aggregate output.
const VisitedTypes = InternPoolIndexSet;

fn isLeafAggregate(ip: *const InternPool, ty: InternPool.Index) bool {
    const key = ip.indexToKey(ty);
    const field_types = switch (key) {
        .struct_type => ip.loadStructType(ty).field_types.get(ip),
        else => return false,
    };
    for (field_types) |field_type| {
        switch (ip.indexToKey(field_type)) {
            .simple_type, .int_type, .enum_type, .error_set_type, .inferred_error_set_type, .vector_type, .opaque_type => {},
            else => return false,
        }
    }
    return true;
}

/// Convert an InternPool type to a Type union string.
/// Recursively handles nested types like pointers and optionals.
/// Note: name_map is optional - pass null when type stringification doesn't need name registration.
fn typeToString(name_map: ?*std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index) []const u8 {
    var visited: VisitedTypes = .{};
    return typeToStringInner(name_map, field_map, arena, ip, ty, &visited);
}

/// Public wrapper for typeToString for use by updateNav.
/// Doesn't register names since we don't have name maps in updateNav.
pub fn typeToStringForGlobal(arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index) []const u8 {
    return typeToString(null, null, arena, ip, ty);
}

const array_type_prefix = ".{ .array = .{ .len = ";

/// Short arrays that hold pointers are tracked element by element, and longer ones with a sample of
/// three. The others are one element that stands for all of them.
fn arrayTypeString(arena: std.mem.Allocator, ip: *const InternPool, arr: InternPool.Key.ArrayType, child_str: []const u8) []const u8 {
    const is_tracked = arr.len > 0 and
        !std.mem.startsWith(u8, child_str, deferred_type_prefix) and
        elementContent(ip, arr.child, 0) == .pointers;
    if (!is_tracked) return typeStringWithRegionMultiplicity(arena, child_str);
    if (arr.len > max_array_elements) {
        return clr_allocator.allocPrint(arena, "{s}{d}, .is_sample = true, .to = &{s} }} }}", .{ array_type_prefix, sample_len, child_str }, null);
    }
    return clr_allocator.allocPrint(arena, "{s}{d}, .to = &{s} }} }}", .{ array_type_prefix, arr.len, child_str }, null);
}

/// What the elements of an array hold. The elements can only be merged into one again if they
/// consist of plain values, pointers, optionals, structs and arrays.
fn elementContent(ip: *const InternPool, ty: InternPool.Index, depth: u8) enum { plain, pointers, unsupported } {
    if (depth > 8) return .unsupported; // nested too deeply, maybe recursive
    switch (ty) {
        .manyptr_u8_type, .manyptr_const_u8_type, .manyptr_const_u8_sentinel_0_type => return .pointers,
        .slice_const_u8_type, .slice_const_u8_sentinel_0_type => return .pointers,
        .none => return .unsupported,
        else => {},
    }
    const field_types = switch (ip.indexToKey(ty)) {
        .simple_type, .int_type, .enum_type, .vector_type => return .plain,
        .ptr_type => |ptr| return if (ip.indexToKey(ptr.child) == .func_type) .unsupported else .pointers,
        .opt_type => |child| return elementContent(ip, child, depth + 1),
        .array_type => |arr| return elementContent(ip, arr.child, depth + 1),
        .tuple_type => |t| t.types.get(ip),
        .struct_type => blk: {
            if (isAllocatorType(ip, ty) or isHashMapType(ip, ty)) return .unsupported;
            const loaded = ip.loadStructType(ty);
            if (loaded.layout == .@"packed" or !hasFieldTypes(loaded.field_types.get(ip))) return .unsupported;
            break :blk loaded.field_types.get(ip);
        },
        else => return .unsupported,
    };
    var has_pointers = false;
    for (field_types) |field_type| switch (elementContent(ip, field_type, depth + 1)) {
        .plain => {},
        .pointers => has_pointers = true,
        .unsupported => return .unsupported,
    };
    return if (has_pointers) .pointers else .plain;
}

pub fn typeStringWithRegionMultiplicity(arena: std.mem.Allocator, type_str: []const u8) []const u8 {
    if (std.mem.startsWith(u8, type_str, array_type_prefix)) {
        // The elements of the inner arrays aren't told apart either
        const child_start = std.mem.indexOfScalar(u8, type_str, '&').? + 1;
        const child_str = type_str[child_start .. type_str.len - " } }".len];
        return typeStringWithRegionMultiplicity(arena, child_str);
    }
    // An array of arrays is one element as well
    if (std.mem.endsWith(u8, type_str, ".multiplicity = .region } }")) return type_str;
    if (std.mem.eql(u8, type_str, ".{ .scalar = .{} }")) {
        return ".{ .scalar = .{ .multiplicity = .region } }";
    }
    if (std.mem.startsWith(u8, type_str, deferred_type_prefix)) {
        return clr_allocator.allocPrint(arena, "{s}_region", .{type_str}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .@\"struct\" = &.{")) {
        if (std.mem.endsWith(u8, type_str, ", .is_packed = true } }")) {
            return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region, .is_packed = true }} }}", .{type_str[0 .. type_str.len - ", .is_packed = true } }".len]}, null);
        }
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .@\"union\" = &.{")) {
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .pointer = .{")) {
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .optional = .{")) {
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .errorunion = .{")) {
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.startsWith(u8, type_str, ".{ .allocator = .{")) {
        return clr_allocator.allocPrint(arena, "{s}, .multiplicity = .region }} }}", .{type_str[0 .. type_str.len - " } }".len]}, null);
    }
    if (std.mem.eql(u8, type_str, ".{ .fnptr = .{} }")) {
        return ".{ .fnptr = .{ .multiplicity = .region } }";
    }
    return type_str;
}

// =============================================================================
// Deferred types
// =============================================================================
//
// Zig resolves the fields of a struct or union only once something needs its layout. A function
// that just passes a pointer around doesn't, so the fields can be missing when that function is
// generated, and another function can still cause them to be resolved later. Codegen runs in
// parallel with semantic analysis, so writing down what is known at that moment would make the
// output depend on timing. Instead, the function refers to a constant, which is emitted at the end
// of compilation, when every layout that the program needs has been resolved.
// =============================================================================

const deferred_type_prefix = "type_";

var deferred_types: std.AutoHashMapUnmanaged(InternPool.Index, void) = .empty;
/// Functions are generated on several threads.
var deferred_types_lock: clr_allocator.SpinLock = .{};
/// Set once semantic analysis is over, so no more types can be resolved.
var layouts_are_final: bool = false;

/// Must be called at runtime, see allocator.zig.
pub fn init() void {
    deferred_types = .empty;
    deferred_types_lock = .{};
    layouts_are_final = false;
}

fn hasFieldTypes(field_types: []const InternPool.Index) bool {
    // The compiler fills these in one by one, and never removes them again.
    return std.mem.indexOfScalar(InternPool.Index, field_types, .none) == null;
}

/// If the fields of a struct or union aren't known yet, returns a reference to a constant that
/// `emitDeferredTypes` defines.
fn deferredTypeString(arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index) ?[]const u8 {
    const is_known = switch (ip.indexToKey(ty)) {
        // Allocators and hash maps are recognized by name, so their fields don't matter
        .struct_type => isAllocatorType(ip, ty) or isHashMapType(ip, ty) or hasFieldTypes(ip.loadStructType(ty).field_types.get(ip)),
        .union_type => hasFieldTypes(ip.loadUnionType(ty).field_types.get(ip)),
        else => true,
    };
    if (is_known) return null;

    // Nothing in the program looks inside this type. Leave out the fields, so that an analysis that
    // tries to access one crashes.
    if (layouts_are_final) return switch (ip.indexToKey(ty)) {
        .union_type => clr_allocator.allocPrint(arena, ".{{ .@\"union\" = &.{{ .type_id = {d}, .variants = &.{{}} }} }}", .{@intFromEnum(ty)}, null),
        else => clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{@intFromEnum(ty)}, null),
    };

    deferred_types_lock.lock();
    defer deferred_types_lock.unlock();
    deferred_types.put(clr_allocator.allocator(), ty, {}) catch @panic("out of memory");
    return clr_allocator.allocPrint(arena, deferred_type_prefix ++ "{d}", .{@intFromEnum(ty)}, null);
}

/// Define the constants that `deferredTypeString` refers to. Call this when semantic analysis is over.
pub fn emitDeferredTypes(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: *clr.FieldHashMap, ip: *const InternPool) []const u8 {
    layouts_are_final = true;
    const allocator = clr_allocator.allocator();
    var result: std.ArrayListUnmanaged(u8) = .empty;
    var it = deferred_types.keyIterator();
    while (it.next()) |ty| {
        const type_str = typeToString(name_map, field_map, allocator, ip, ty.*);
        const id: u32 = @intFromEnum(ty.*);
        for ([_][]const u8{ "", "_region" }, [_][]const u8{ type_str, typeStringWithRegionMultiplicity(allocator, type_str) }) |suffix, value| {
            const parts = [_][]const u8{
                clr_allocator.allocPrint(allocator, "const " ++ deferred_type_prefix ++ "{d}{s}: clr.Type = ", .{ id, suffix }, null),
                value,
                ";\n",
            };
            for (parts) |part| result.appendSlice(allocator, part) catch @panic("out of memory");
        }
    }
    return result.items;
}

/// Inner function with cycle detection via visited set.
fn typeToStringInner(name_map: ?*std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index, visited: *VisitedTypes) []const u8 {
    // Handle well-known type indices first (no InternPool lookup needed)
    return switch (ty) {
        .void_type => ".{ .void = {} }",
        .noreturn_type => ".{ .void = {} }",
        .none => ".{ .scalar = .{} }",
        // Common scalar types
        .u8_type, .u16_type, .u32_type, .u64_type, .u128_type, .usize_type => ".{ .scalar = .{} }",
        .i8_type, .i16_type, .i32_type, .i64_type, .i128_type, .isize_type => ".{ .scalar = .{} }",
        .f16_type, .f32_type, .f64_type, .f80_type, .f128_type => ".{ .scalar = .{} }",
        .bool_type, .c_char_type, .comptime_int_type, .comptime_float_type => ".{ .scalar = .{} }",
        .undefined_type, .null_type, .anyerror_type, .type_type => ".{ .scalar = .{} }",
        // Many-pointers are pointer → region → element (same as slices)
        .manyptr_u8_type, .manyptr_const_u8_type, .manyptr_const_u8_sentinel_0_type => ".{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } }",
        // Slices are pointer → region → element
        .slice_const_u8_type, .slice_const_u8_sentinel_0_type => ".{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } }",
        // For other types, need to look up in InternPool
        else => if (deferredTypeString(arena, ip, ty)) |deferred| deferred else if (name_map) |nm| typeToStringLookup(nm, field_map, arena, ip, ty, visited) else typeToStringLookupNoNames(arena, ip, ty, visited),
    };
}

/// Look up a non-well-known type without name registration (for callers without name_map).
fn typeToStringLookupNoNames(arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const type_key = ip.indexToKey(ty);
    return switch (type_key) {
        .simple_type => |simple| switch (simple) {
            .void => ".{ .void = {} }",
            .noreturn => ".{ .void = {} }",
            else => ".{ .scalar = .{} }",
        },
        .ptr_type => |ptr| blk: {
            // Function pointers get their own refinement type
            if (ip.indexToKey(ptr.child) == .func_type) {
                break :blk ".{ .fnptr = .{} }";
            }
            const child_str = typeToStringInner(null, null, arena, ip, ptr.child, visited);
            // Slices and many-pointers are pointer → region → element
            if (ptr.flags.size == .slice or ptr.flags.size == .many) {
                const region_child = typeStringWithRegionMultiplicity(arena, child_str);
                break :blk clr_allocator.allocPrint(arena, ".{{ .pointer = .{{ .to = &{s} }} }}", .{region_child}, null);
            }
            break :blk clr_allocator.allocPrint(arena, ".{{ .pointer = .{{ .to = &{s} }} }}", .{child_str}, null);
        },
        .opt_type => |child| blk: {
            const child_str = typeToStringInner(null, null, arena, ip, child, visited);
            break :blk clr_allocator.allocPrint(arena, ".{{ .optional = .{{ .to = &{s} }} }}", .{child_str}, null);
        },
        .error_union_type => |eu| blk: {
            const payload_str = typeToStringInner(null, null, arena, ip, eu.payload_type, visited);
            break :blk clr_allocator.allocPrint(arena, ".{{ .errorunion = .{{ .to = &{s} }} }}", .{payload_str}, null);
        },
        .array_type => |arr| blk: {
            const child_str = typeToStringInner(null, null, arena, ip, arr.child, visited);
            break :blk arrayTypeString(arena, ip, arr, child_str);
        },
        // Only struct/union types can cause cycles - check visited only for these
        .struct_type => blk: {
            // Check for well-known struct type: std.mem.Allocator
            if (isAllocatorType(ip, ty)) {
                break :blk formatAllocatorType(arena, @intFromEnum(ty));
            }
            if (isHashMapType(ip, ty)) {
                break :blk formatHashMapType(arena, @intFromEnum(ty));
            }
            if (visited.contains(ty) and !isLeafAggregate(ip, ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            if (!visited.contains(ty)) visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk structTypeToStringSimple(arena, ip, ty, visited);
        },
        .union_type => blk: {
            if (visited.contains(ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk unionTypeToStringSimple(arena, ip, ty, visited);
        },
        // Enums, ints, and error sets are scalars (we don't track them individually)
        // (floats come through .simple_type as f32_type, f64_type, etc.)
        .enum_type, .int_type, .error_set_type, .inferred_error_set_type => ".{ .scalar = .{} }",
        // Vector types (SIMD) are scalars - we don't track elements individually
        .vector_type => ".{ .scalar = .{} }",
        // Opaque types are treated as scalars (we can't inspect their internals)
        .opaque_type => ".{ .scalar = .{} }",
        // Tuples are treated like structs
        .tuple_type => |t| blk: {
            if (visited.contains(ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk tupleTypeToStringSimple(arena, ip, t, ty, visited);
        },
        // Bare function types (not behind a pointer) - function pointers are handled in .ptr_type
        .func_type => ".{ .unimplemented = {} }",
        else => ".{ .unimplemented = {} }",
    };
}

/// Simple union type string without name registration (for global variables)
/// Format: .{ .@"union" = &.{ .type_id = ID, .variants = &.{ TYPE_1, ... } } }
fn unionTypeToStringSimple(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const loaded = ip.loadUnionType(type_index);
    const field_types = loaded.field_types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"union\" = &.{{ .type_id = {d}, .variants = &.{{}} }} }}", .{type_id}, null);
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"union\" = &.{{ .type_id = {d}, .variants = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }
        const field_type_str = typeToStringInner(null, null, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Simple struct type string without name registration (for global variables)
/// Format: .{ .@"struct" = &.{ .type_id = ID, .fields = &.{ TYPE_1, ... } } }
fn structTypeToStringSimple(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const loaded = ip.loadStructType(type_index);
    const field_types = loaded.field_types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }
        const field_type_str = typeToStringInner(null, null, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Convert a tuple type to a Type string (tuple is like a struct without field names)
/// Format: .{ .@"struct" = &.{ .type_id = ID, .fields = &.{ TYPE_1, TYPE_2, ... } } }
fn tupleTypeToString(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, t: InternPool.Key.TupleType, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const field_types = t.types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }
        const field_type_str = typeToStringInner(name_map, field_map, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Simple tuple type string without name registration (for global variables)
/// Format: .{ .@"struct" = &.{ .type_id = ID, .fields = &.{ TYPE_1, ... } } }
fn tupleTypeToStringSimple(arena: std.mem.Allocator, ip: *const InternPool, t: InternPool.Key.TupleType, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const field_types = t.types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }
        const field_type_str = typeToStringInner(null, null, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Convert a type to string for global variables, with optional init value for per-field undefined tracking.
/// If init_val is an aggregate, checks each field element for .undef and wraps those field types.
pub fn typeToStringForGlobalWithInit(arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index, init_val: InternPool.Index) []const u8 {
    // For struct types with aggregate init, check each field for undefined
    const type_key = ip.indexToKey(ty);
    if (type_key == .struct_type and init_val != .none) {
        const init_key = ip.indexToKey(init_val);
        if (init_key == .aggregate) {
            return structTypeToStringWithInit(arena, ip, ty, init_key.aggregate);
        }
    }
    if (init_val == .none) return typeToStringForGlobal(arena, ip, ty);
    var visited: VisitedTypes = .{};
    return constantTypeString(arena, ip, ty, init_val, &visited);
}

/// The type of a constant, marked with what the value says about it: which slices are empty, and
/// which fields of a struct are undefined.
fn constantTypeString(arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index, value: InternPool.Index, visited: *VisitedTypes) []const u8 {
    switch (ip.indexToKey(value)) {
        .slice => |slice| {
            const type_str = typeToStringInner(null, null, arena, ip, ty, visited);
            if (!isZero(ip, slice.len)) return type_str;
            const pointer_end = " } }";
            if (!std.mem.endsWith(u8, type_str, pointer_end)) @panic("the type of a slice is not a pointer");
            return clr_allocator.allocPrint(arena, "{s}, .empty = true{s}", .{ type_str[0 .. type_str.len - pointer_end.len], pointer_end }, null);
        },
        .opt => |opt| if (opt.val == .none or !ip.isUndef(opt.val)) {
            const type_key = ip.indexToKey(ty);
            if (type_key == .opt_type and opt.val == .none) {
                const child_str = typeToStringInner(null, null, arena, ip, type_key.opt_type, visited);
                return clr_allocator.allocPrint(arena, ".{{ .null = .{{ .to = &{s} }} }}", .{child_str}, null);
            }
            if (type_key == .opt_type) {
                const payload_str = constantTypeString(arena, ip, type_key.opt_type, opt.val, visited);
                return clr_allocator.allocPrint(arena, ".{{ .optional = .{{ .to = &{s} }} }}", .{payload_str}, null);
            }
        },
        .error_union => |error_union| if (error_union.val == .payload and !ip.isUndef(error_union.val.payload)) {
            const type_key = ip.indexToKey(ty);
            if (type_key == .error_union_type) {
                const payload_str = constantTypeString(arena, ip, type_key.error_union_type.payload_type, error_union.val.payload, visited);
                return clr_allocator.allocPrint(arena, ".{{ .errorunion = .{{ .to = &{s} }} }}", .{payload_str}, null);
            }
        },
        .aggregate => |aggregate| {
            const has_fields = ip.indexToKey(ty) == .struct_type and !isAllocatorType(ip, ty) and !isHashMapType(ip, ty);
            const is_nested = visited.contains(ty) and !isLeafAggregate(ip, ty);
            if (has_fields and !is_nested and visited.count() <= 20) {
                visited.put(arena, ty, {}) catch @panic("out of memory");
                return aggregateValueToStringInner(arena, ip, ty, aggregate, visited);
            }
        },
        else => {},
    }
    return typeToStringInner(null, null, arena, ip, ty, visited);
}

/// The value of a field or element of a constant. Null if the constant doesn't have one for it.
pub fn _aggregateElement(aggregate: InternPool.Key.Aggregate, index: usize) ?InternPool.Index {
    return switch (aggregate.storage) {
        .elems => |elems| if (index < elems.len) elems[index] else null,
        .repeated_elem => |elem| elem, // all of them are the same, e.g. null
        .bytes => null, // only used for arrays
    };
}

fn isZero(ip: *const InternPool, value: InternPool.Index) bool {
    return switch (ip.indexToKey(value)) {
        .int => |int| switch (int.storage) {
            .u64 => |x| x == 0,
            .i64 => |x| x == 0,
            .big_int => |x| x.eqlZero(),
        },
        else => false,
    };
}

/// Struct type string with per-field undefined tracking based on init values.
/// Format: .{ .@"struct" = &.{ .type_id = ID, .fields = &.{ TYPE_1, ... } } }
fn structTypeToStringWithInit(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, agg: InternPool.Key.Aggregate) []const u8 {
    const loaded = ip.loadStructType(type_index);
    const field_types = loaded.field_types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
    }

    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    var visited: VisitedTypes = .{};
    defer visited.deinit(arena);

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }
        // Check if this field's init value is undefined
        const field_value = _aggregateElement(agg, i);
        const field_is_undef = if (field_value) |value| ip.isUndef(value) else false;

        const field_type_str = if (field_value != null and !field_is_undef)
            constantTypeString(arena, ip, field_type, field_value.?, &visited)
        else
            typeToStringInner(null, null, arena, ip, field_type, &visited);
        if (field_is_undef) {
            // Wrap in .undefined
            const wrapped = clr_allocator.allocPrint(arena, ".{{ .undefined = .{{ .to = &{s} }} }}", .{field_type_str}, null);
            result.appendSlice(arena, wrapped) catch @panic("out of memory");
        } else {
            result.appendSlice(arena, field_type_str) catch @panic("out of memory");
        }
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Simple struct type string without visited tracking (for repeated_elem case)
fn structTypeToStringSimpleNoVisited(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index) []const u8 {
    var visited: VisitedTypes = .{};
    defer visited.deinit(arena);
    return structTypeToStringSimple(arena, ip, type_index, &visited);
}

/// Look up a non-well-known type in the InternPool.
fn typeToStringLookup(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, ty: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const type_key = ip.indexToKey(ty);
    return switch (type_key) {
        .simple_type => |simple| switch (simple) {
            .void => ".{ .void = {} }",
            .noreturn => ".{ .void = {} }",
            else => ".{ .scalar = .{} }",
        },
        .ptr_type => |ptr| blk: {
            // Function pointers get their own refinement type
            if (ip.indexToKey(ptr.child) == .func_type) {
                break :blk ".{ .fnptr = .{} }";
            }
            const child_str = typeToStringInner(name_map, field_map, arena, ip, ptr.child, visited);
            // Slices and many-pointers are pointer → region → element
            if (ptr.flags.size == .slice or ptr.flags.size == .many) {
                const region_child = typeStringWithRegionMultiplicity(arena, child_str);
                break :blk clr_allocator.allocPrint(arena, ".{{ .pointer = .{{ .to = &{s} }} }}", .{region_child}, null);
            }
            break :blk clr_allocator.allocPrint(arena, ".{{ .pointer = .{{ .to = &{s} }} }}", .{child_str}, null);
        },
        .opt_type => |child| blk: {
            // opt_type payload is the child type directly (not a struct with .child)
            const child_str = typeToStringInner(name_map, field_map, arena, ip, child, visited);
            break :blk clr_allocator.allocPrint(arena, ".{{ .optional = .{{ .to = &{s} }} }}", .{child_str}, null);
        },
        .error_union_type => |eu| blk: {
            // error_union_type has payload_type field
            const payload_str = typeToStringInner(name_map, field_map, arena, ip, eu.payload_type, visited);
            break :blk clr_allocator.allocPrint(arena, ".{{ .errorunion = .{{ .to = &{s} }} }}", .{payload_str}, null);
        },
        .array_type => |arr| blk: {
            const child_str = typeToStringInner(name_map, field_map, arena, ip, arr.child, visited);
            break :blk arrayTypeString(arena, ip, arr, child_str);
        },
        // Only struct/union types can cause cycles - check visited only for these
        .struct_type => blk: {
            // Check for well-known struct type: std.mem.Allocator
            if (isAllocatorType(ip, ty)) {
                break :blk formatAllocatorType(arena, @intFromEnum(ty));
            }
            if (isHashMapType(ip, ty)) {
                break :blk formatHashMapType(arena, @intFromEnum(ty));
            }
            if (visited.contains(ty) and !isLeafAggregate(ip, ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            if (!visited.contains(ty)) visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk structTypeToString(name_map, field_map, arena, ip, ty, visited);
        },
        .union_type => blk: {
            if (visited.contains(ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk unionTypeToString(name_map, field_map, arena, ip, ty, visited);
        },
        // Enums, ints, and error sets are scalars (we don't track them individually)
        // (floats come through .simple_type as f32_type, f64_type, etc.)
        .enum_type, .int_type, .error_set_type, .inferred_error_set_type => ".{ .scalar = .{} }",
        // Vector types (SIMD) are scalars - we don't track elements individually
        .vector_type => ".{ .scalar = .{} }",
        // Opaque types are treated as scalars (we can't inspect their internals)
        .opaque_type => ".{ .scalar = .{} }",
        // Tuples are treated like structs
        .tuple_type => |t| blk: {
            if (visited.contains(ty)) {
                break :blk clr_allocator.allocPrint(arena, ".{{ .recursive = {d} }}", .{@intFromEnum(ty)}, null);
            }
            visited.put(arena, ty, {}) catch @panic("out of memory");
            break :blk tupleTypeToString(name_map, field_map, arena, ip, t, ty, visited);
        },
        // Bare function types (not behind a pointer) - function pointers are handled in .ptr_type
        .func_type => ".{ .unimplemented = {} }",
        else => ".{ .unimplemented = {} }",
    };
}

/// Convert a struct type to a Type string with type_id and field types.
/// Format: .{ .@"struct" = &.{ .type_id = ID, .packed = BOOL, .fields = &.{ TYPE_1, TYPE_2, ... } } }
/// Field names are registered as a side effect into name_map and field_map.
fn structTypeToString(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const loaded = ip.loadStructType(type_index);
    const field_types = loaded.field_types.get(ip);
    const field_names = loaded.field_names.get(ip);

    // Use InternPool index as unique type_id for this struct type
    const type_id: u32 = @intFromEnum(type_index);

    // Check if this is a packed struct
    const is_packed = loaded.layout == .@"packed";

    if (field_types.len == 0) {
        if (is_packed) {
            return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}}, .is_packed = true }} }}", .{type_id}, null);
        } else {
            return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
        }
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    // Build field types string
    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }

        // Get field name and register it using InternPool index (side effect)
        const name_str = field_names[i];
        const field_name_id: u32 = @intFromEnum(name_str);
        registerNameWithId(name_map, field_name_id, name_str.toSlice(ip));

        // Register field mapping: {type_id, field_index} -> field_name_id
        if (field_map) |fm| {
            registerFieldName(fm, type_id, @intCast(i), field_name_id);
        }

        // Get the inner type string
        const field_type_str = typeToStringInner(name_map, field_map, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    // Close fields array and add is_packed if needed
    if (is_packed) {
        result.appendSlice(arena, " }, .is_packed = true } }") catch @panic("out of memory");
    } else {
        result.appendSlice(arena, " } } }") catch @panic("out of memory");
    }
    return result.items;
}

/// Convert a union type to a Type string with type_id and variant types.
/// Format: .{ .@"union" = &.{ .type_id = ID, .variants = &.{ TYPE_1, TYPE_2, ... } } }
/// Field names are registered as a side effect into name_map and field_map.
fn unionTypeToString(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: ?*clr.FieldHashMap, arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, visited: *VisitedTypes) []const u8 {
    const loaded = ip.loadUnionType(type_index);
    const field_types = loaded.field_types.get(ip);

    // Use InternPool index as unique type_id for this union type
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"union\" = &.{{ .type_id = {d}, .variants = &.{{}} }} }}", .{type_id}, null);
    }

    // Limit recursion depth - type too deeply nested
    if (visited.count() > 20) {
        return ".{ .unimplemented = {} }";
    }

    // Build variant types string
    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"union\" = &.{{ .type_id = {d}, .variants = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }

        // Get field name from union's tag type and register it using InternPool index (side effect)
        const field_name_id: u32 = if (getUnionFieldNameInfo(ip, loaded.enum_tag_type, i)) |info| blk: {
            registerNameWithId(name_map, info.id, info.name);
            break :blk info.id;
        } else 0;

        // Register field mapping: {type_id, field_index} -> field_name_id
        if (field_map) |fm| {
            registerFieldName(fm, type_id, @intCast(i), field_name_id);
        }

        // Get the inner type string
        const field_type_str = typeToStringInner(name_map, field_map, arena, ip, field_type, visited);
        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

/// Get field name from union's tag enum type.
/// Info about a union field name: ID (InternPool index) and display name
const UnionFieldNameInfo = struct {
    id: u32, // InternPool index of the name (globally unique)
    name: []const u8, // Display name for error messages
};

fn getUnionFieldNameInfo(ip: *const InternPool, tag_type_idx: InternPool.Index, field_index: usize) ?UnionFieldNameInfo {
    // If tag type is none/invalid, no field names available
    if (tag_type_idx == .none) return null;

    const key = ip.indexToKey(tag_type_idx);
    switch (key) {
        .enum_type => {
            const loaded_enum = ip.loadEnumType(tag_type_idx);
            const names = loaded_enum.field_names.get(ip);
            if (field_index < names.len) {
                const name_str = names[field_index];
                return .{ .id = @intFromEnum(name_str), .name = name_str.toSlice(ip) };
            }
        },
        else => {},
    }
    return null;
}

/// Convert an aggregate VALUE (not just type) to a Type string with field-level undefined.
/// This inspects each field's value to determine if it's undefined.
/// Format: .{ .@"struct" = &.{ .type_id = ID, .fields = &.{ TYPE_OR_UNDEFINED, ... } } }
fn aggregateValueToString(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, agg: InternPool.Key.Aggregate) []const u8 {
    var visited: VisitedTypes = .{};
    return aggregateValueToStringInner(arena, ip, type_index, agg, &visited);
}

fn aggregateValueToStringInner(arena: std.mem.Allocator, ip: *const InternPool, type_index: InternPool.Index, agg: InternPool.Key.Aggregate, visited: *VisitedTypes) []const u8 {
    const loaded = ip.loadStructType(type_index);
    const field_types = loaded.field_types.get(ip);
    const type_id: u32 = @intFromEnum(type_index);

    if (field_types.len == 0) {
        return clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{}} }} }}", .{type_id}, null);
    }

    // Build field types string with undefined info from values
    var result: std.ArrayListUnmanaged(u8) = .empty;
    const header = clr_allocator.allocPrint(arena, ".{{ .@\"struct\" = &.{{ .type_id = {d}, .fields = &.{{ ", .{type_id}, null);
    result.appendSlice(arena, header) catch @panic("out of memory");

    for (field_types, 0..) |field_type, i| {
        if (i > 0) {
            result.appendSlice(arena, ", ") catch @panic("out of memory");
        }

        // Check if this field's value is undefined
        const field_value = _aggregateElement(agg, i);
        const is_field_undef = if (field_value) |value| ip.isUndef(value) else false;

        const inner_type_str = if (field_value != null and !is_field_undef)
            constantTypeString(arena, ip, field_type, field_value.?, visited)
        else
            typeToStringInner(null, null, arena, ip, field_type, visited);
        // If field is undefined, wrap it in .undefined
        const field_type_str = if (is_field_undef)
            clr_allocator.allocPrint(arena, ".{{ .undefined = .{{ .to = &{s} }} }}", .{inner_type_str}, null)
        else
            inner_type_str;

        result.appendSlice(arena, field_type_str) catch @panic("out of memory");
    }

    result.appendSlice(arena, " } } }") catch @panic("out of memory");
    return result.items;
}

fn payloadStore(info: *const FnInfo, datum: Data) []const u8 {
    // bin_op: lhs = destination ptr, rhs = source value
    const is_undef = isUndefRef(info.ip, datum.bin_op.rhs);

    // Get ptr string - can be .inst or .interned
    const ptr_str: []const u8 = if (datum.bin_op.lhs.toIndex()) |idx|
        clr_allocator.allocPrint(info.arena, ".{{ .inst = {d} }}", .{@intFromEnum(idx)}, null)
    else if (datum.bin_op.lhs.toInterned()) |interned_idx| blk: {
        // Register globals (side effect)
        registerAddress(info, interned_idx);
        const ip_idx: u32 = @intFromEnum(interned_idx);
        const ty = info.ip.typeOf(interned_idx);
        const ty_str = typeToString(null, null, info.arena, info.ip, ty);
        break :blk clr_allocator.allocPrint(info.arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = {s} }} }}", .{ ip_idx, ty_str }, null);
    } else ".{ .interned = .{ .ip_idx = 0, .ty = .{ .unimplemented = {} } } }";

    // Check if storing an interned Allocator value - emit special allocator source
    if (datum.bin_op.rhs.toInterned()) |interned_idx| {
        const ty = info.ip.typeOf(interned_idx);
        if (isAllocatorType(info.ip, ty)) {
            // Extract the allocator type ID from the vtable
            const alloc_info = extractAllocatorTypeFromInterned(info.ip, interned_idx);
            const rhs_ip_idx: u32 = @intFromEnum(interned_idx);
            return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {s}, .src = .{{ .interned = .{{ .ip_idx = {d}, .ty = .{{ .allocator = .{{ .type_id = {d} }} }} }} }} }}", .{ ptr_str, rhs_ip_idx, alloc_info.id }, null);
        }
    }

    const src_str = if (is_undef)
        // Wrap the type in .undefined when storing undefined
        srcStringUndef(info.arena, info.ip, datum.bin_op.rhs)
    else
        srcString(info, datum.bin_op.rhs);
    return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {s}, .src = {s} }}", .{ ptr_str, src_str }, null);
}

fn payloadLoad(info: *const FnInfo, datum: Data, inst_index: usize) []const u8 {
    // ty_op.ty is a Ref to the result type (used for fallback type)
    const fallback_ty_str = instTypeString(info, datum.ty_op.ty);

    // Detect packed struct RMW pattern: load is part of read-modify-write if
    // there's a subsequent store to the same pointer with bit_or as source.
    const is_packed_rmw = detectPackedRmw(info, datum, inst_index);
    const rmw_str: []const u8 = if (is_packed_rmw) ", .is_packed_rmw = true" else "";

    // Look ahead for dbg_var_val targeting this load to get the variable name
    const name_str: []const u8 = if (lookupDbgVarValName(info, inst_index)) |name_id|
        clr_allocator.allocPrint(info.arena, ", .name_id = {d}", .{name_id}, null)
    else
        "";

    // Check for .none first (toIndex asserts on .none)
    if (datum.ty_op.operand == .none) {
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = .{{ .interned = .{{ .ip_idx = 0, .ty = {s} }} }}{s}{s} }}", .{ fallback_ty_str, rmw_str, name_str }, null);
    }
    if (datum.ty_op.operand.toIndex()) |idx| {
        // Runtime instruction index
        const ptr = @intFromEnum(idx);
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = .{{ .inst = {d} }}{s}{s} }}", .{ ptr, rmw_str, name_str }, null);
    } else if (datum.ty_op.operand.toInterned()) |interned_idx| {
        // Register globals and pointers to their fields (side effect)
        registerAddress(info, interned_idx);
        const ip_idx: u32 = @intFromEnum(interned_idx);
        const ty = info.ip.typeOf(interned_idx);
        const ty_str = typeToString(null, null, info.arena, info.ip, ty);
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = .{{ .interned = .{{ .ip_idx = {d}, .ty = {s} }} }}{s}{s} }}", .{ ip_idx, ty_str, rmw_str, name_str }, null);
    } else {
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = .{{ .interned = .{{ .ip_idx = 0, .ty = {s} }} }}{s}{s} }}", .{ fallback_ty_str, rmw_str, name_str }, null);
    }
}

/// Look ahead to see if the next instruction is dbg_var_val targeting this load.
/// If so, returns the name_id for the variable name. Otherwise returns null.
fn lookupDbgVarValName(info: *const FnInfo, inst_index: usize) ?u32 {
    // Check next instruction only - dbg_var_val immediately follows its target
    const next_idx = inst_index + 1;
    if (next_idx >= info.tags.len) return null;

    const next_tag = info.tags[next_idx];
    if (next_tag != .dbg_var_val) return null;

    // Check if dbg_var_val's operand points to this instruction
    const dbg_data = info.data[next_idx];
    const operand_ref = dbg_data.pl_op.operand;
    const operand_idx = operand_ref.toIndex() orelse return null;
    if (@intFromEnum(operand_idx) != inst_index) return null;

    // Extract and register the variable name
    const name_index = dbg_data.pl_op.payload;
    const name = extractString(info.extra, name_index);
    const name_id = registerName(info.name_map, name);
    return name_id;
}

/// Detect if this load is part of a packed struct RMW (read-modify-write) pattern.
/// The pattern is: bitcast -> load -> ... -> bit_or -> store(same ptr)
/// The bit_or → store pattern is specific to packed struct field assignment.
fn detectPackedRmw(info: *const FnInfo, datum: Data, inst_index: usize) bool {
    // Load must be from an instruction (not interned)
    if (datum.ty_op.operand == .none) return false;
    const ptr_idx = datum.ty_op.operand.toIndex() orelse return false;
    const ptr_inst: usize = @intFromEnum(ptr_idx);

    // The pointer must be from a bitcast (packed field access casts to backing type)
    if (ptr_inst >= info.tags.len) return false;
    switch (info.tags[ptr_inst]) {
        .bit_cast, .ptr_cast => {},
        else => return false,
    }

    // Look ahead for store to same pointer with bit_or source
    // Search within a reasonable range (RMW pattern is usually within ~10 instructions)
    const search_limit = @min(inst_index + 20, info.tags.len);
    for (inst_index + 1..search_limit) |i| {
        const tag = info.tags[i];
        if (tag == .store or tag == .store_safe) {
            const store_data = info.data[i];
            // Check if store targets the same pointer (the bitcast result)
            const store_ptr = store_data.bin_op.lhs.toIndex() orelse continue;
            if (@intFromEnum(store_ptr) != ptr_inst) continue;

            // Check if store source is a bit_or
            const store_src = store_data.bin_op.rhs.toIndex() orelse continue;
            const src_inst: usize = @intFromEnum(store_src);
            if (src_inst >= info.tags.len) continue;
            if (info.tags[src_inst] == .bit_or) {
                return true;
            }
        }
    }
    return false;
}

/// ret_ptr returns a pointer to the return value storage.
/// Uses .ty field which contains the pointer type.
fn payloadRetPtr(info: *const FnInfo, datum: Data) []const u8 {
    // datum.ty is the pointer type (e.g., *Container)
    // We need to extract the pointee type for the handler
    const ptr_type = datum.ty.toIntern();
    const ptr_key = info.ip.indexToKey(ptr_type);
    const pointee_type: InternPool.Index = switch (ptr_key) {
        .ptr_type => |p| p.child,
        else => .none,
    };
    if (pointee_type == .none) {
        return ".{ .ty = .{ .unimplemented = {} } }";
    }
    const ty_str = typeToString(info.name_map, info.field_map, info.arena, info.ip, pointee_type);
    return clr_allocator.allocPrint(info.arena, ".{{ .ty = {s} }}", .{ty_str}, null);
}

/// ret_load loads from ret_ptr to complete return.
/// Uses .un_op field which is the ret_ptr instruction index.
fn payloadRetLoad(info: *const FnInfo, datum: Data) []const u8 {
    // un_op is the operand (ret_ptr instruction)
    if (datum.un_op.toIndex()) |idx| {
        return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {d} }}", .{@intFromEnum(idx)}, null);
    }
    return ".{}";
}

/// Payload for set_union_tag - sets the active tag of a union.
/// Extracts union pointer, field index, and field type from the interned tag value.
fn payloadSetUnionTag(info: *const FnInfo, datum: Data) []const u8 {
    // bin_op: lhs = union ptr, rhs = new tag value (interned enum)
    const ptr_src = srcString(info, datum.bin_op.lhs);

    // Extract field index and field type from interned enum tag value
    var field_index: ?u32 = null;
    var field_type: ?InternPool.Index = null;

    const tag_ref = datum.bin_op.rhs;
    if (tag_ref.toInterned()) |interned_idx| {
        const key = info.ip.indexToKey(interned_idx);
        if (key == .enum_tag) {
            // Get the integer value from the enum tag
            const int_idx = key.enum_tag.int;
            const int_key = info.ip.indexToKey(int_idx);
            if (int_key == .int) {
                // Extract the actual integer value
                field_index = switch (int_key.int.storage) {
                    .u64 => |v| @intCast(v),
                    .i64 => |v| @intCast(v),
                    .big_int => |big| big.toInt(u32) catch null,
                };

                // Try to get field type from the enum's associated union
                const enum_type_idx = key.enum_tag.ty;
                const enum_key = info.ip.indexToKey(enum_type_idx);
                if (enum_key == .enum_type) {
                    // Check if this enum is a generated tag from a union
                    switch (enum_key.enum_type) {
                        .generated_union_tag => |union_type_idx| {
                            // Found the union! Get field type at field_index
                            const loaded_union = info.ip.loadUnionType(union_type_idx);
                            if (field_index) |idx| {
                                const field_types = loaded_union.field_types.get(info.ip);
                                if (idx < field_types.len) {
                                    field_type = field_types[idx];
                                }
                            }
                        },
                        else => {},
                    }
                }
            }
        }
    }

    const ty_str = if (field_type) |ft|
        typeToString(null, null, info.arena, info.ip, ft)
    else
        ".{ .unimplemented = {} }"; // Fallback for untagged unions or errors

    return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {s}, .field_index = {?d}, .ty = {s} }}", .{ ptr_src, field_index, ty_str }, null);
}

/// Payload for get_union_tag - gets the active tag from a union.
/// Uses ty_op: operand is the union value.
fn payloadGetUnionTag(info: *const FnInfo, datum: Data) []const u8 {
    const operand: ?usize = if (datum.ty_op.operand.toIndex()) |idx| @intFromEnum(idx) else null;
    return clr_allocator.allocPrint(info.arena, ".{{ .operand = {?d} }}", .{operand}, null);
}

fn payloadDbg(info: *const FnInfo, datum: Data) []const u8 {
    const operand = datum.pl_op.operand;
    const name_index = datum.pl_op.payload;

    // Extract the pointer instruction being named
    const ptr: ?usize = if (operand.toIndex()) |idx| @intFromEnum(idx) else null;

    // Extract the variable name from extra as NullTerminatedString
    const name = extractString(info.extra, name_index);

    // Register the name and get its ID for interned lookup
    const name_id = registerName(info.name_map, name);

    return clr_allocator.allocPrint(info.arena, ".{{ .ptr = {?d}, .name_id = {d} }}", .{ ptr, name_id }, null);
}

fn extractString(extra: []const u32, start: u32) []const u8 {
    // Extra stores strings as sequences of u32s containing packed bytes
    const bytes: [*]const u8 = @ptrCast(extra[start..].ptr);
    // Find null terminator
    var len: usize = 0;
    while (bytes[len] != 0) : (len += 1) {}
    return bytes[0..len];
}

const CallParts = struct {
    called: []const u8,
    args: []const u8,
    return_type: []const u8,
};

fn payloadCallParts(info: *const FnInfo, datum: Data) CallParts {
    // Call uses pl_op: operand is callee, payload indexes into extra
    // extra[payload] is args_len, followed by args_len Refs
    const callee_ref = datum.pl_op.operand;
    const payload_index = datum.pl_op.payload;
    const args_len = info.extra[payload_index];

    // Get called function and return type
    const called_str, const return_type_str = if (callee_ref.toIndex()) |idx| blk: {
        // Indirect call through function pointer (load, slice_elem_val, etc.)
        const callee_idx = @intFromEnum(idx);
        // Format as IndirectCall struct so Inst.call can identify indirect calls
        const called = clr_allocator.allocPrint(info.arena, "Inst.IndirectCall{{ .inst = {d} }}", .{callee_idx}, null);
        // Get the fnptr's type to extract return type
        const ret_type = getIndirectCallReturnType(info, callee_idx);
        break :blk .{ called, ret_type };
    } else if (callee_ref.toInterned()) |ip_idx| blk: {
        // Check if this is a function pointer constant (&function_name)
        if (extractFunctionFromPointer(info.ip, ip_idx)) |resolved_func_idx| {
            // Successfully resolved function - add to call targets for tree shaking
            info.call_targets.append(clr_allocator.allocator(), .{
                .index = @intFromEnum(resolved_func_idx),
                .arity = args_len,
                .fqn = getFunctionFqn(info.ip, resolved_func_idx),
            }) catch {};
            // Direct call to known function - use InternPool index as func_index
            const called = clr_allocator.allocPrint(info.arena, "fn_{d}", .{@intFromEnum(resolved_func_idx)}, null);
            const ret_type = extractFunctionReturnType(info.name_map, info.field_map, info.arena, info.ip, resolved_func_idx);
            break :blk .{ called, ret_type };
        } else {
            // Function value not resolved, but we can still try to get return type from pointer type
            info.call_targets.append(clr_allocator.allocator(), .{
                .index = @intFromEnum(ip_idx),
                .arity = args_len,
                .fqn = getFunctionFqn(info.ip, ip_idx),
            }) catch {};
            const called = clr_allocator.allocPrint(info.arena, "fn_{d}", .{@intFromEnum(ip_idx)}, null);
            // Try to get return type from pointer-to-function type
            const ret_type = extractReturnTypeFromPtrType(info.name_map, info.field_map, info.arena, info.ip, ip_idx) orelse
                ".{ .unimplemented = {} }";
            break :blk .{ called, ret_type };
        }
    } else .{ "null", ".{ .unimplemented = {} }" };

    // Build args slice string: &[_]Src{ Arg, Arg, ... }
    // Args are tagged unions: .{ .inst = N } or .{ .interned = ... }
    var args_str: []const u8 = "&[_]Src{";
    var first = true;

    var i: u32 = 0;
    while (i < args_len) : (i += 1) {
        const arg_ref: Ref = @enumFromInt(info.extra[payload_index + 1 + i]);
        if (arg_ref.toIndex()) |idx| {
            // Runtime value from local instruction - pass instruction index
            // srcSliceToGidSlice will look up results[idx].refinement at runtime
            const inst_idx = @intFromEnum(idx);
            if (first) {
                args_str = clr_allocator.allocPrint(info.arena, "{s} Src{{ .inst = {d} }}", .{ args_str, inst_idx }, null);
                first = false;
            } else {
                args_str = clr_allocator.allocPrint(info.arena, "{s}, Src{{ .inst = {d} }}", .{ args_str, inst_idx }, null);
            }
        } else if (arg_ref.toInterned()) |interned_idx| {
            // Skip zero-sized types - they have no runtime representation
            const val_type = info.ip.typeOf(interned_idx);
            if (isZeroSizedType(info.ip, val_type)) continue;
            // Use srcString to properly handle globals, function pointers, etc.
            // srcString returns ".{ .xxx = ... }" - strip leading "." for struct init
            const src_str = srcString(info, arg_ref);
            const inner_str = if (src_str.len > 0 and src_str[0] == '.') src_str[1..] else src_str;
            if (first) {
                args_str = clr_allocator.allocPrint(info.arena, "{s} Src{s}", .{ args_str, inner_str }, null);
                first = false;
            } else {
                args_str = clr_allocator.allocPrint(info.arena, "{s}, Src{s}", .{ args_str, inner_str }, null);
            }
        }
    }
    args_str = clr_allocator.allocPrint(info.arena, "{s} }}", .{args_str}, null);

    return .{ .called = called_str, .args = args_str, .return_type = return_type_str };
}

/// Detect if a Ref is an undefined value (typed or untyped).
/// Uses InternPool to detect typed undef like `undefined` of type `u8`.
fn isUndefRef(ip: *const InternPool, ref: Ref) bool {
    // First check for untyped undef constants
    switch (ref) {
        .undef, .undef_bool, .undef_usize, .undef_u1 => return true,
        else => {},
    }
    // Check for typed undef via InternPool lookup
    const index = ref.toInterned() orelse return false;
    return ip.isUndef(index);
}

/// Check if a type is zero-sized (has no runtime representation).
/// Zero-sized types in Zig:
/// - void
/// - u0 and i0
/// - Arrays/vectors with len 0 or zero-bit element type
/// - Enums with only 1 tag
/// - Structs with all zero-bit fields
/// - Unions with only 1 field which is zero-bit
fn isZeroSizedType(ip: *const InternPool, type_index: InternPool.Index) bool {
    const type_key = ip.indexToKey(type_index);
    return switch (type_key) {
        .simple_type => |simple| simple == .void,
        .int_type => |int_info| int_info.bits == 0,
        .array_type => |array_info| array_info.len == 0 or isZeroSizedType(ip, array_info.child),
        .vector_type => |vector_info| vector_info.len == 0 or isZeroSizedType(ip, vector_info.child),
        .struct_type => blk: {
            const loaded = ip.loadStructType(type_index);
            if (loaded.field_types.len == 0) break :blk true;
            // Check if all fields are zero-sized
            for (loaded.field_types.get(ip)) |field_type| {
                if (!isZeroSizedType(ip, field_type)) break :blk false;
            }
            break :blk true;
        },
        .enum_type => blk: {
            const loaded = ip.loadEnumType(type_index);
            break :blk loaded.field_names.len == 1;
        },
        .union_type => blk: {
            const loaded = ip.loadUnionType(type_index);
            if (loaded.field_types.len != 1) break :blk false;
            break :blk isZeroSizedType(ip, loaded.field_types.get(ip)[0]);
        },
        else => false,
    };
}

/// Get the result type of an AIR instruction by its index.
/// Returns null if the type can't be determined.
fn getInstResultType(_: *const InternPool, tags: []const Tag, data: []const Data, inst_idx: usize) ?InternPool.Index {
    if (inst_idx >= tags.len or inst_idx >= data.len) return null;
    const tag = tags[inst_idx];

    // Read the data safely
    const datum = data[inst_idx];

    return switch (tag) {
        // Tags that store result type in ty_op.ty
        .alloc,
        .bit_cast,
        .bit_cast_safe,
        .ptr_cast,
        .ptr_from_int,
        .int_from_ptr,
        .error_cast,
        .error_from_int,
        .int_from_error,
        .union_from_enum,
        .array_to_vector,
        .load,
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => datum.ty_op.ty.toIntern(),
        // Block, aggregate_init, and slice store result type in ty_pl.ty
        .block, .aggregate_init, .slice => datum.ty_pl.ty.toIntern(),
        else => null,
    };
}

/// Get the return type string for an indirect call through a function pointer.
/// The callee_idx is the instruction that produces the function pointer value.
fn getIndirectCallReturnType(info: *const FnInfo, callee_idx: usize) []const u8 {
    // Get the type of the instruction that produces the fnptr
    const fnptr_type = getInstResultType(info.ip, info.tags, info.data, callee_idx) orelse {
        return ".{ .unimplemented = {} }";
    };

    // The type should be a pointer to a function
    const type_key = info.ip.indexToKey(fnptr_type);
    const func_type_idx = switch (type_key) {
        .ptr_type => |pt| pt.child, // Dereference pointer to get function type
        .func_type => fnptr_type, // Already a function type (shouldn't happen but handle it)
        else => return ".{ .unimplemented = {} }",
    };

    // Get the function type to access return_type
    const func_type_key = info.ip.indexToKey(func_type_idx);
    const return_type_idx = switch (func_type_key) {
        .func_type => |ft| ft.return_type,
        else => return ".{ .unimplemented = {} }",
    };

    // Convert return type to string
    return typeToString(info.name_map, info.field_map, info.arena, info.ip, return_type_idx);
}

/// Get the container type for a struct/union field access operation.
/// The operand is a pointer to the container - we get its type and dereference it.
fn getContainerType(ip: *const InternPool, tags: []const Tag, data: []const Data, operand: Ref) ?InternPool.Index {
    // If operand is interned, get its type directly
    if (operand.toInterned()) |interned_idx| {
        const ty = ip.typeOf(interned_idx);
        const type_key = ip.indexToKey(ty);
        return switch (type_key) {
            .ptr_type => |pt| pt.child, // Dereference pointer to get container
            else => null,
        };
    }
    // If operand is an instruction, get its result type
    if (operand.toIndex()) |idx| {
        const ptr_type = getInstResultType(ip, tags, data, @intFromEnum(idx)) orelse return null;
        const type_key = ip.indexToKey(ptr_type);
        return switch (type_key) {
            .ptr_type => |pt| pt.child, // Dereference pointer to get container
            else => null,
        };
    }
    return null;
}

/// Get the field name ID for a field access operation (struct_field_ptr).
/// The operand is a pointer to the container - we dereference it.
/// Returns 0 if the container type cannot be traced.
fn getFieldNameId(info: *const FnInfo, operand: Ref, field_index: usize) u32 {
    // First check for interned operand (comptime known)
    if (operand.toInterned()) |interned_idx| {
        const ty = info.ip.typeOf(interned_idx);
        const type_key = info.ip.indexToKey(ty);
        const container = switch (type_key) {
            .ptr_type => |pt| pt.child,
            else => return 0,
        };
        return lookupFieldName(info.name_map, info.ip, container, field_index);
    }

    // Operand is an instruction reference
    if (operand.toIndex()) |_| {
        const container = getContainerType(info.ip, info.tags, info.data, operand) orelse return 0;
        return lookupFieldName(info.name_map, info.ip, container, field_index);
    }

    return 0;
}

/// Get the field name ID for a field access operation (struct_field_val).
/// The operand is the container value itself (not a pointer).
/// Returns 0 if the container type cannot be traced.
fn getFieldNameIdFromValue(info: *const FnInfo, operand: Ref, field_index: usize) u32 {
    // If operand is interned, get its type directly (it IS the container)
    if (operand.toInterned()) |interned_idx| {
        const container = info.ip.typeOf(interned_idx);
        return lookupFieldName(info.name_map, info.ip, container, field_index);
    }

    // Operand is an instruction reference - get its result type directly
    if (operand.toIndex()) |idx| {
        const container = getInstResultType(info.ip, info.tags, info.data, @intFromEnum(idx)) orelse return 0;
        return lookupFieldName(info.name_map, info.ip, container, field_index);
    }

    return 0;
}

/// Look up field name from a container type (struct or union)
/// Returns 0 if the container type is invalid or not a struct/union.
fn lookupFieldName(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), ip: *const InternPool, container_type: InternPool.Index, field_index: usize) u32 {
    // Validate container_type is within reasonable bounds
    // InternPool indices shouldn't be extremely large values like 0x10000000
    if (@intFromEnum(container_type) > 100000) return 0;

    const type_key = ip.indexToKey(container_type);
    return switch (type_key) {
        .struct_type => blk: {
            const loaded = ip.loadStructType(container_type);
            const name_str = loaded.field_names.get(ip)[field_index];
            const name_id = @intFromEnum(name_str);
            registerNameWithId(name_map, name_id, name_str.toSlice(ip));
            break :blk name_id;
        },
        .union_type => blk: {
            const loaded = ip.loadUnionType(container_type);
            const info = getUnionFieldNameInfo(ip, loaded.enum_tag_type, field_index) orelse break :blk 0;
            registerNameWithId(name_map, info.id, info.name);
            break :blk info.id;
        },
        else => 0,
    };
}

/// Count the number of arg instructions (function parameters)
fn countArgs(tags: []const Tag) u32 {
    var count: u32 = 0;
    for (tags) |tag| {
        if (tag == .arg) count += 1;
    }
    return count;
}

/// Generate parameter list string - unified signature with args slice
fn buildParamList(arena: std.mem.Allocator, arg_count: u32) []const u8 {
    _ = arena;
    // Unified FnInterpreter signature: all functions take args: []const Gid
    // Inst.call converts Src slice to Gid slice before calling
    // Use named parameter if function has args, anonymous if not
    if (arg_count == 0) return ", _: []const Gid";
    return ", args: []const Gid";
}

/// Check if an interned function reference is a debug.* function that should be pruned
fn isDebugCall(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isDebugFqn(fqn);
}

/// Check if an interned function reference is an Allocator.create call
fn isAllocatorCreate(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorCreateFqn(fqn);
}

/// Check if an interned function reference is an Allocator.destroy call
fn isAllocatorDestroy(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorDestroyFqn(fqn);
}

/// Check if an interned function reference is an Allocator.alloc call (slice allocation)
fn isAllocatorAlloc(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorAllocFqn(fqn);
}

/// Check if an interned function reference is an Allocator.free call (slice deallocation)
fn isAllocatorFree(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorFreeFqn(fqn);
}

/// Check if an interned function reference is an Allocator.alignedAlloc call
fn isAllocatorAlignedAlloc(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorAlignedAllocFqn(fqn);
}

/// Check if an interned function reference is an Allocator.resize call
fn isAllocatorResize(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorResizeFqn(fqn);
}

/// Check if an interned function reference is an Allocator.remap call
fn isAllocatorRemap(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorRemapFqn(fqn);
}

/// Check if an interned function reference is an Allocator.realloc call
fn isAllocatorRealloc(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorReallocFqn(fqn);
}

/// Check if an interned function reference is an Allocator.dupe call
fn isAllocatorDupe(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorDupeFqn(fqn);
}

/// Check if an interned function reference is an Allocator.dupeSentinel call
fn isAllocatorDupeSentinel(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isAllocatorDupeSentinelFqn(fqn);
}

/// Check if an interned function reference is an ArenaAllocator.deinit call
fn isArenaDeinit(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isArenaDeinitFqn(fqn);
}

/// Check if an interned function reference is an ArenaAllocator.allocator call
fn isArenaAllocator(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isArenaAllocatorFqn(fqn);
}

/// Check if an interned function reference is an ArenaAllocator.init call
fn isArenaInit(ip: *const InternPool, datum: Data) bool {
    const fqn = getCallFqn(ip, datum) orelse return false;
    return isArenaInitFqn(fqn);
}

/// Extract FQN from a call instruction's callee reference.
/// Strips __func_XXXX suffix from generic instantiations so shims can match base names.
fn getCallFqn(ip: *const InternPool, datum: Data) ?[]const u8 {
    const callee_ref = datum.pl_op.operand;
    const ip_idx = callee_ref.toInterned() orelse return null;

    const key = ip.indexToKey(ip_idx);
    switch (key) {
        .func => |func_key| {
            const nav = ip.getNav(func_key.owner_nav);
            const fqn = nav.fqn.toSlice(ip);
            return stripAnonSuffix(fqn);
        },
        .ptr => |ptr| {
            // Function pointer - try to get name from nav
            switch (ptr.base_addr) {
                .nav => |nav_idx| {
                    const nav = ip.getNav(nav_idx);
                    const fqn = nav.fqn.toSlice(ip);
                    return stripAnonSuffix(fqn);
                },
                else => return null,
            }
        },
        .@"extern" => |e| {
            // Extern C functions have a name field directly - prefix with (extern)
            const name = e.name.toSlice(ip);
            return clr_allocator.allocPrint(clr_allocator.allocator(), "(extern){s}", .{name}, null);
        },
        else => return null,
    }
}

/// Strip __func_XXXX suffix from an FQN.
/// Generic instantiations get suffixes like "mem.eql__func_4163".
/// We strip these so shims can match the base name "mem.eql".
pub fn stripAnonSuffix(fqn: []const u8) []const u8 {
    const anon_marker = "__func_";
    if (std.mem.indexOf(u8, fqn, anon_marker)) |idx| {
        return fqn[0..idx];
    }
    return fqn;
}

/// Info about an allocator type: both the ID (for unique tracking) and display name (for errors)
const AllocatorTypeInfo = struct {
    id: u32, // InternPool index of nav.fqn (globally unique) or hash for runtime allocators
    name: []const u8, // Display name for error messages (e.g., "PageAllocator")
};

/// Extract allocator type from the first argument to create/destroy
/// Returns InternPool index of nav.fqn (for uniqueness) and display name (for error messages)
fn extractAllocatorType(ip: *const InternPool, datum: Data, extra: []const u32, tags: []const Tag, data: []const Data) AllocatorTypeInfo {
    const payload_index = datum.pl_op.payload;
    const args_len = extra[payload_index];
    if (args_len == 0) return .{ .id = 0, .name = "unknown" };

    // First argument is the allocator (self)
    const arg_ref: Ref = @enumFromInt(extra[payload_index + 1]);

    // Check if it's an interned value (comptime allocator)
    if (arg_ref.toInterned()) |ip_idx| {
        const arg_key = ip.indexToKey(ip_idx);
        switch (arg_key) {
            .aggregate => |agg| {
                // Allocator struct: [ptr, vtable]
                switch (agg.storage) {
                    .elems => |elems| {
                        if (elems.len >= 2) {
                            const vtable_elem = elems[1];
                            if (vtable_elem != .none) {
                                const vtable_key = ip.indexToKey(vtable_elem);
                                switch (vtable_key) {
                                    .ptr => |ptr| {
                                        switch (ptr.base_addr) {
                                            .nav => |nav_idx| {
                                                const nav = ip.getNav(nav_idx);
                                                const fqn = nav.fqn.toSlice(ip);
                                                // FQN is like "heap.PageAllocator.vtable"
                                                // Use FQN hash as type_id for shim compatibility
                                                const fqn_id = fqnTypeId(fqn);
                                                // Extract "PageAllocator" for display
                                                return .{ .id = fqn_id, .name = extractAllocatorName(fqn) };
                                            },
                                            else => {},
                                        }
                                    },
                                    else => {},
                                }
                            }
                        }
                    },
                    else => {},
                }
            },
            else => {},
        }
        return .{ .id = 0, .name = "comptime_unknown" };
    }

    // It's an inst_ref - trace to find source (use hash for runtime allocators)
    if (arg_ref.toIndex()) |inst_idx| {
        const name = traceAllocatorType(tags, data, ip, @intFromEnum(inst_idx), 0);
        // Use hash with high bit set for runtime allocators (no InternPool index available)
        const hash = std.hash.Wyhash.hash(0, name);
        return .{ .id = @as(u32, @truncate(hash | 0x80000000)), .name = name };
    }

    return .{ .id = 0, .name = "unknown" };
}

/// Extract the allocator instruction index from the first argument to create/destroy.
/// Returns null if the allocator is interned (comptime) - in that case, type_id is reliable.
/// Returns the instruction index if the allocator comes from an instruction (runtime) -
/// in that case, the runtime handler should check the refinement for the actual type_id.
fn extractAllocatorInst(datum: Data, extra: []const u32) ?usize {
    const payload_index = datum.pl_op.payload;
    const args_len = extra[payload_index];
    if (args_len == 0) return null;

    // First argument is the allocator (self)
    const arg_ref: Ref = @enumFromInt(extra[payload_index + 1]);

    // If it's an interned value (comptime allocator), we don't need the inst
    if (arg_ref.toInterned() != null) return null;

    // It's an inst_ref - return the instruction index
    if (arg_ref.toIndex()) |inst_idx| {
        return @intFromEnum(inst_idx);
    }

    return null;
}

/// Extract the arena alloc instruction from arena.deinit() call.
/// The first argument is the loaded arena value - trace back through the load
/// to find the source pointer (the arena alloc instruction).
fn extractArenaInstFromDeinit(info: *const FnInfo, datum: Data) ?usize {
    const payload_index = datum.pl_op.payload;
    const args_len = info.extra[payload_index];
    if (args_len == 0) return null;

    // First argument is the loaded arena value
    const arg_ref: Ref = @enumFromInt(info.extra[payload_index + 1]);

    // Get the instruction index of the load
    const load_inst_idx = arg_ref.toIndex() orelse return null;
    const load_idx: usize = @intFromEnum(load_inst_idx);

    // Check if it's a load instruction
    if (info.tags[load_idx] != .load) return null;

    // Extract the source pointer from the load instruction
    // Load has ty_op data: .ty is the type, .operand is the source pointer
    const load_datum = info.data[load_idx];
    const src_ref = load_datum.ty_op.operand;

    // Get the instruction index of the source pointer (the arena alloc)
    if (src_ref.toIndex()) |src_idx| {
        return @intFromEnum(src_idx);
    }

    return null;
}

/// Extract allocator name from vtable FQN (e.g., "heap.PageAllocator.vtable" -> "PageAllocator")
fn extractAllocatorName(fqn: []const u8) []const u8 {
    // Find "heap." prefix and ".vtable" suffix
    const heap_prefix = "heap.";
    const vtable_suffix = ".vtable";

    var start: usize = 0;
    if (std.mem.indexOf(u8, fqn, heap_prefix)) |idx| {
        start = idx + heap_prefix.len;
    }

    var end = fqn.len;
    if (std.mem.indexOf(u8, fqn, vtable_suffix)) |idx| {
        end = idx;
    }

    if (start < end) {
        return fqn[start..end];
    }
    return fqn;
}

/// Trace through AIR to find allocator type from inst_ref
fn traceAllocatorType(tags: []const Tag, data: []const Data, ip: *const InternPool, inst_idx: usize, depth: u32) []const u8 {
    if (depth > 10) return "runtime_deep";
    if (inst_idx >= tags.len) return "runtime_oob";

    const tag = tags[inst_idx];
    const datum = data[inst_idx];

    switch (tag) {
        .load => {
            const ptr_ref = datum.ty_op.operand;
            if (ptr_ref.toIndex()) |src_idx| {
                return traceAllocatorType(tags, data, ip, @intFromEnum(src_idx), depth + 1);
            }
        },
        .call, .call_always_tail, .call_never_tail, .call_never_inline => {
            // Check if this is a call to .allocator() method
            const callee_ref = datum.pl_op.operand;
            if (callee_ref.toInterned()) |ip_idx| {
                const key = ip.indexToKey(ip_idx);
                switch (key) {
                    .func => |func_key| {
                        const nav = ip.getNav(func_key.owner_nav);
                        const fqn = nav.fqn.toSlice(ip);
                        // Check for pattern like "GeneralPurposeAllocator(...).allocator"
                        if (std.mem.indexOf(u8, fqn, ".allocator")) |_| {
                            // Extract the type name before .allocator
                            return extractTypeFromAllocatorMethod(fqn);
                        }
                    },
                    else => {},
                }
            }
        },
        .struct_field_ptr_index_0, .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3 => {
            // Trace through struct field access
            const base_ref = datum.ty_op.operand;
            if (base_ref.toIndex()) |src_idx| {
                return traceAllocatorType(tags, data, ip, @intFromEnum(src_idx), depth + 1);
            }
        },
        .bit_cast, .ptr_cast => {
            // Trace through cast
            const src_ref = datum.ty_op.operand;
            if (src_ref.toIndex()) |src_idx| {
                return traceAllocatorType(tags, data, ip, @intFromEnum(src_idx), depth + 1);
            }
        },
        .alloc => {
            // We've reached a stack allocation - for runtime allocators, just mark as "Allocator"
            // TODO: Track allocator type through the typing system for better detection
            return "Allocator";
        },
        else => {},
    }

    return "runtime";
}

/// Extract allocator name from type FQN (e.g., "heap.GeneralPurposeAllocator(...)" -> "GeneralPurposeAllocator")
/// For "mem.Allocator" wrapper type, returns "Allocator" to indicate runtime allocator
fn extractAllocatorNameFromType(fqn: []const u8) []const u8 {
    // Check for mem.Allocator - this is a runtime wrapper type
    if (std.mem.eql(u8, fqn, "mem.Allocator")) {
        return "Allocator"; // Generic runtime allocator
    }

    const heap_prefix = "heap.";
    var start: usize = 0;
    if (std.mem.indexOf(u8, fqn, heap_prefix)) |idx| {
        start = idx + heap_prefix.len;
    }

    // Find the end - either "(" for generics or end of string
    var end = fqn.len;
    if (std.mem.indexOf(u8, fqn[start..], "(")) |idx| {
        end = start + idx;
    }

    if (start < end) {
        return fqn[start..end];
    }
    return fqn;
}

/// Extract type from allocator method FQN (e.g., "heap.GeneralPurposeAllocator(...).allocator" -> "GeneralPurposeAllocator")
fn extractTypeFromAllocatorMethod(fqn: []const u8) []const u8 {
    // Find the type name between "heap." and "(" or ".allocator"
    const heap_prefix = "heap.";
    var start: usize = 0;
    if (std.mem.indexOf(u8, fqn, heap_prefix)) |idx| {
        start = idx + heap_prefix.len;
    }

    // Find the end - either "(" for generics or ".allocator"
    var end = fqn.len;
    if (std.mem.indexOf(u8, fqn[start..], "(")) |idx| {
        end = start + idx;
    } else if (std.mem.indexOf(u8, fqn[start..], ".allocator")) |idx| {
        end = start + idx;
    }

    if (start < end) {
        return fqn[start..end];
    }
    return fqn;
}

/// Check if FQN is a debug.* function (testable without InternPool)
pub fn isDebugFqn(fqn: []const u8) bool {
    return std.mem.startsWith(u8, fqn, "debug.");
}

/// Check if FQN is an Allocator.create call (testable without InternPool)
/// Matches patterns like "mem.Allocator.create__func_*" or "std.mem.Allocator.create__func_*"
pub fn isAllocatorCreateFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.create") != null;
}

/// Check if FQN is an Allocator.destroy call (testable without InternPool)
/// Matches patterns like "mem.Allocator.destroy__func_*" or "std.mem.Allocator.destroy__func_*"
pub fn isAllocatorDestroyFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.destroy") != null;
}

/// Check if FQN is an Allocator.alloc call (testable without InternPool)
/// Matches patterns like "mem.Allocator.alloc" for slice allocation
pub fn isAllocatorAllocFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.alloc") != null;
}

/// Check if FQN is an Allocator.free call (testable without InternPool)
/// Matches patterns like "mem.Allocator.free" for slice deallocation
pub fn isAllocatorFreeFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.free") != null;
}

/// Check if FQN is an Allocator.alignedAlloc call (testable without InternPool)
/// Note: alignedAlloc FQN doesn't match the generic "mem.Allocator.alloc" pattern
pub fn isAllocatorAlignedAllocFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.alignedAlloc") != null;
}

/// Check if FQN is an Allocator.resize call (testable without InternPool)
/// resize returns bool - in-place resize attempt
pub fn isAllocatorResizeFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.resize") != null;
}

/// Check if FQN is an Allocator.remap call (testable without InternPool)
/// remap returns ?[]T - resize with potential relocation
pub fn isAllocatorRemapFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.remap") != null;
}

/// Check if FQN is an Allocator.realloc call (testable without InternPool)
/// realloc returns Error![]T - full reallocation
pub fn isAllocatorReallocFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.realloc") != null;
}

/// Check if FQN is an Allocator.dupe call (testable without InternPool)
/// dupe returns Error![]T - allocates copy of slice
pub fn isAllocatorDupeFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.dupe") != null;
}

/// Check if FQN is an Allocator.dupeSentinel call (testable without InternPool)
/// dupeSentinel returns Error![:s]T - allocates copy with a terminator
pub fn isAllocatorDupeSentinelFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.dupeSentinel") != null;
}

/// Check if FQN is std.hash_map.HashMapUnmanaged.header. HashMapUnmanaged is an alias of `Custom`.
/// Anchored at the start, because std.array_hash_map has a `Custom` too.
pub fn isHashMapHeaderFqn(fqn: []const u8) bool {
    return (std.mem.startsWith(u8, fqn, "hash_map.Custom(") or
        std.mem.startsWith(u8, fqn, "std.hash_map.Custom(")) and
        std.mem.endsWith(u8, fqn, ".header");
}

/// Check if FQN is a std.hash_map.HashMap type, and not a type that is declared inside one.
pub fn isHashMapFqn(fqn: []const u8) bool {
    if (!std.mem.startsWith(u8, fqn, "hash_map.HashMap(") and
        !std.mem.startsWith(u8, fqn, "std.hash_map.HashMap(")) return false;
    // The parenthesis that ends the arguments must be the last character
    var depth: usize = 0;
    for (fqn, 0..) |char, i| {
        if (char == '(') depth += 1;
        if (char != ')') continue;
        depth -= 1;
        if (depth == 0) return i == fqn.len - 1;
    }
    return false;
}

/// Compute a type_id from an FQN string.
/// Uses a hash to ensure consistent IDs between codegen and runtime shims.
/// The hash is truncated to u32 for compatibility with existing type_id fields.
pub fn fqnTypeId(fqn: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0, fqn));
}

/// Check if FQN is an ArenaAllocator.deinit call (testable without InternPool)
pub fn isArenaDeinitFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.deinit") != null;
}

/// Check if FQN is an ArenaAllocator.allocator call (testable without InternPool)
pub fn isArenaAllocatorFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.allocator") != null;
}

/// Check if FQN is an ArenaAllocator.init call (testable without InternPool)
pub fn isArenaInitFqn(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.init") != null;
}

/// Get the return type string for a call instruction's callee.
fn getCallReturnType(info: *const FnInfo, datum: Data) []const u8 {
    const callee_ref = datum.pl_op.operand;
    const ip_idx = callee_ref.toInterned() orelse return ".{ .unimplemented = {} }";
    const resolved_func_idx = extractFunctionFromPointer(info.ip, ip_idx) orelse ip_idx;
    return extractFunctionReturnType(info.name_map, info.field_map, info.arena, info.ip, resolved_func_idx);
}

/// Format an allocator type string with the given type_id.
/// Used for generating .allocator refinement types.
/// Testable without InternPool.
pub fn formatAllocatorType(arena: std.mem.Allocator, type_id: u32) []const u8 {
    return clr_allocator.allocPrint(arena, ".{{ .allocator = .{{ .type_id = {d} }} }}", .{type_id}, null);
}

pub fn formatHashMapType(arena: std.mem.Allocator, type_id: u32) []const u8 {
    return clr_allocator.allocPrint(arena, ".{{ .hashmap = .{{ .type_id = {d} }} }}", .{type_id}, null);
}

pub fn isHashMapType(ip: *const InternPool, type_idx: InternPool.Index) bool {
    if (type_idx == .none) return false;
    if (@intFromEnum(type_idx) <= @intFromEnum(InternPool.Index.empty_tuple)) return false;
    return switch (ip.indexToKey(type_idx)) {
        .struct_type => isHashMapFqn(ip.loadStructType(type_idx).fqn.toSlice(ip)),
        else => false,
    };
}

/// Check if a type (by InternPool index) is std.mem.Allocator.
/// Returns true if the type is a struct named "mem.Allocator".
pub fn isAllocatorType(ip: *const InternPool, type_idx: InternPool.Index) bool {
    if (type_idx == .none) return false;
    // Skip built-in types/values (they can't be std.mem.Allocator)
    // Built-in indices go from 0 to empty_tuple (last predefined value)
    if (@intFromEnum(type_idx) <= @intFromEnum(InternPool.Index.empty_tuple)) return false;
    const type_key = ip.indexToKey(type_idx);
    switch (type_key) {
        .struct_type => {
            const loaded = ip.loadStructType(type_idx);
            const name = loaded.fqn.toSlice(ip);
            return std.mem.eql(u8, name, "mem.Allocator");
        },
        else => return false,
    }
}

/// Check if a call returns std.mem.Allocator and return the allocator type info.
/// Returns null if the call doesn't return Allocator.
fn getCallAllocatorReturnInfo(ip: *const InternPool, datum: Data) ?AllocatorTypeInfo {
    const callee_ref = datum.pl_op.operand;
    const ip_idx = callee_ref.toInterned() orelse return null;

    // Get function return type
    const func_key = ip.indexToKey(ip_idx);
    const func_ty = switch (func_key) {
        .func => |f| f.ty,
        else => return null,
    };

    const func_type_key = ip.indexToKey(func_ty);
    const return_type_idx = switch (func_type_key) {
        .func_type => |ft| ft.return_type,
        else => return null,
    };

    // Check if return type is std.mem.Allocator
    if (!isAllocatorType(ip, return_type_idx)) return null;

    // Get the callee's FQN to extract the allocator type
    const nav = switch (func_key) {
        .func => |f| ip.getNav(f.owner_nav),
        else => return null,
    };
    const fqn = nav.fqn.toSlice(ip);

    // FQN is like "heap.GeneralPurposeAllocator(...).allocator" or similar
    // Use FQN hash as type_id for shim compatibility
    const fqn_id = fqnTypeId(fqn);
    const type_name = extractTypeFromAllocatorMethod(fqn);

    return .{ .id = fqn_id, .name = type_name };
}

/// Extract allocator type info from an interned Allocator aggregate value.
/// Returns the type ID (from vtable nav FQN) and display name.
fn extractAllocatorTypeFromInterned(ip: *const InternPool, interned_idx: InternPool.Index) AllocatorTypeInfo {
    const val_key = ip.indexToKey(interned_idx);
    switch (val_key) {
        .aggregate => |agg| {
            // Allocator struct: [ptr, vtable]
            switch (agg.storage) {
                .elems => |elems| {
                    if (elems.len >= 2) {
                        const vtable_elem = elems[1];
                        if (vtable_elem != .none) {
                            const vtable_key = ip.indexToKey(vtable_elem);
                            switch (vtable_key) {
                                .ptr => |ptr| {
                                    switch (ptr.base_addr) {
                                        .nav => |nav_idx| {
                                            const nav = ip.getNav(nav_idx);
                                            const fqn = nav.fqn.toSlice(ip);
                                            // FQN is like "heap.PageAllocator.vtable"
                                            // Use FQN hash as type_id for shim compatibility
                                            const fqn_id = fqnTypeId(fqn);
                                            // Extract "PageAllocator" for display
                                            return .{ .id = fqn_id, .name = extractAllocatorName(fqn) };
                                        },
                                        else => {},
                                    }
                                },
                                else => {},
                            }
                        }
                    }
                },
                else => {},
            }
        },
        else => {},
    }
    return .{ .id = 0, .name = "comptime_unknown" };
}

/// Check if a Ref points to a value of type std.mem.Allocator.
/// Works for both interned values and instruction references.
pub fn isAllocatorRef(ip: *const InternPool, ref: Ref, tags: []const Tag, data: []const Data) bool {
    if (ref.toInterned()) |interned_idx| {
        const ty = ip.typeOf(interned_idx);
        return isAllocatorType(ip, ty);
    }
    if (ref.toIndex()) |inst_idx| {
        // Get the result type of the instruction
        const ty = getInstResultType(ip, tags, data, @intFromEnum(inst_idx)) orelse return false;
        return isAllocatorType(ip, ty);
    }
    return false;
}

/// Extract the pointer source being destroyed from a destroy call.
/// destroy(self, ptr) - the second argument (index 1) is the pointer.
/// Returns a Src string like ".{ .inst = N }" or ".{ .interned = ... }"
fn extractDestroyPtrSrc(info: *const FnInfo, datum: Data) ?[]const u8 {
    const payload_index = datum.pl_op.payload;
    const args_len = info.extra[payload_index];

    // destroy has 2 args: (self, ptr) - we want arg index 1
    if (args_len < 2) return null;

    const ptr_arg_ref: Ref = @enumFromInt(info.extra[payload_index + 1 + 1]); // +1 for args_len, +1 for second arg
    if (ptr_arg_ref.toIndex()) |idx| {
        return clr_allocator.allocPrint(info.arena, ".{{ .inst = {d} }}", .{@intFromEnum(idx)}, null);
    } else if (ptr_arg_ref.toInterned()) |interned_idx| {
        // Register globals (side effect)
        _ = tryGlobalRef(info, interned_idx);
        const ip_idx: u32 = @intFromEnum(interned_idx);
        const ty = info.ip.typeOf(interned_idx);
        const ty_str = typeToString(null, null, info.arena, info.ip, ty);
        return clr_allocator.allocPrint(info.arena, ".{{ .interned = .{{ .ip_idx = {d}, .ty = {s} }} }}", .{ ip_idx, ty_str }, null);
    }
    return null;
}

// =============================================================================
// FunctionGen - Represents a function to generate (main or branch)
// =============================================================================

const SubTag = union(enum) {
    cond_br_true,
    cond_br_false,
    /// Remap success branch - like cond_br_true but injects RemapBranch tag
    remap_true: struct {
        call_idx: u32,
    },
    /// Remap failure branch - like cond_br_false but injects RemapBranch tag
    remap_false: struct {
        call_idx: u32,
    },
    switch_case: struct {
        case_index: u32,
        num_cases: u32,
        /// If switching on a union tag, this contains the union inst and field index
        union_tag: ?UnionTagCheck = null,
    },
    loop_switch_case: struct {
        case_index: u32,
        num_cases: u32,
        loop_switch_inst: u32,
    },
    loop_body,
};

const FunctionGen = union(enum) {
    /// Full function (entry point into the codegen)
    full: struct {
        func_index: u32,
    },
    /// Sub function (branch of a conditional)
    sub: struct {
        func_index: u32,
        instr_index: u32,
        tag: SubTag,
        body_indices: []const u32,
    },

    /// Generate function name
    fn name(self: FunctionGen, arena: std.mem.Allocator) []const u8 {
        return switch (self) {
            .full => |f| clr_allocator.allocPrint(arena, "fn_{d}", .{f.func_index}, null),
            .sub => |s| switch (s.tag) {
                .cond_br_true, .remap_true => clr_allocator.allocPrint(arena, "fn_{d}_cond_br_true_{d}", .{
                    s.func_index,
                    s.instr_index,
                }, null),
                .cond_br_false, .remap_false => clr_allocator.allocPrint(arena, "fn_{d}_cond_br_false_{d}", .{
                    s.func_index,
                    s.instr_index,
                }, null),
                .switch_case => |sc| clr_allocator.allocPrint(arena, "fn_{d}_switch_case_{d}_{d}", .{
                    s.func_index,
                    sc.case_index,
                    s.instr_index,
                }, null),
                .loop_switch_case => |lsc| clr_allocator.allocPrint(arena, "fn_{d}_loop_switch_case_{d}_{d}", .{
                    s.func_index,
                    lsc.case_index,
                    s.instr_index,
                }, null),
                .loop_body => clr_allocator.allocPrint(arena, "fn_{d}_loop_body_{d}", .{
                    s.func_index,
                    s.instr_index,
                }, null),
            },
        };
    }

    /// Generate function signature/header (opening)
    /// For sub functions, discard_caller_params is unused (kept for API compatibility)
    fn header(self: FunctionGen, arena: std.mem.Allocator, params: []const u8, fqn: []const u8, file_path: []const u8, base_line: u32, num_insts: usize, discard_caller_params: bool) []const u8 {
        _ = discard_caller_params;
        return switch (self) {
            // FnInterpreter signature: *Context, *Refinements, Gid, []const Gid
            .full => |f| clr_allocator.allocPrint(arena,
                \\fn fn_{d}(ctx: *Context, refinements: *Refinements, return_gid: Gid{s}) anyerror!Gid {{
                \\    ctx.meta.file = "{s}";
                \\    ctx.base_line = {d};
                \\    try ctx.push_fn("{s}");
                \\    defer ctx.pop_fn();
                \\
                \\    const results = try Inst.make_results_list(ctx.allocator, {d});
                \\    defer Inst.clear_results_list(results, ctx.allocator);
                \\
                \\    var early_returns: @import("std").ArrayListUnmanaged(State) = .empty;
                \\    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
                \\
                \\    const base_gid: Gid = @intCast(refinements.list.items.len);
                \\    const state = State{{ .ctx = ctx, .results = results, .refinements = refinements, .return_gid = return_gid, .base_gid = base_gid, .early_returns = &early_returns }};
                \\
                \\
            , .{ f.func_index, params, file_path, base_line, fqn, num_insts }, null),
            .sub => |s| switch (s.tag) {
                .cond_br_true, .remap_true => clr_allocator.allocPrint(arena,
                    \\fn fn_{d}_cond_br_true_{d}(state: State) anyerror!void {{
                    \\
                , .{ s.func_index, s.instr_index }, null),
                .cond_br_false, .remap_false => clr_allocator.allocPrint(arena,
                    \\fn fn_{d}_cond_br_false_{d}(state: State) anyerror!void {{
                    \\
                , .{ s.func_index, s.instr_index }, null),
                .switch_case => |sc| clr_allocator.allocPrint(arena,
                    \\fn fn_{d}_switch_case_{d}_{d}(state: State) anyerror!void {{
                    \\
                , .{ s.func_index, sc.case_index, s.instr_index }, null),
                .loop_switch_case => |lsc| clr_allocator.allocPrint(arena,
                    \\fn fn_{d}_loop_switch_case_{d}_{d}(state: State) anyerror!void {{
                    \\
                , .{ s.func_index, lsc.case_index, s.instr_index }, null),
                .loop_body => clr_allocator.allocPrint(arena,
                    \\fn fn_{d}_loop_body_{d}(state: State) anyerror!void {{
                    \\
                , .{ s.func_index, s.instr_index }, null),
            },
        };
    }

    /// Generate function footer (closing)
    fn footer(self: FunctionGen, arena: std.mem.Allocator, can_end_program: bool) []const u8 {
        return switch (self) {
            .full => clr_allocator.allocPrint(arena,
                \\    try Inst.mergeEarlyReturns(state);
                \\    try Inst.onFinish(state);
                \\    refinements.testValid(base_gid);
                \\    return {s};
                \\}}
                \\
            , .{if (can_end_program) "Inst.returnedGid(state)" else "return_gid"}, null),
            .sub => clr_allocator.allocPrint(arena,
                \\}}
                \\
                \\
            , .{}, null),
        };
    }

    /// Check if this is a sub function (needs different refinements handling)
    fn isSub(self: FunctionGen) bool {
        return self == .sub;
    }
};

/// Extract body indices from a block instruction
/// Returns null if extraction fails
fn extractBlockBody(block_idx: u32, data: []const Data, extra: []const u32) ?[]const u32 {
    if (block_idx >= data.len) return null;
    const block_data = data[block_idx];
    const payload_index = block_data.ty_pl.payload;
    if (payload_index >= extra.len) return null;
    const body_len = extra[payload_index];
    if (body_len == 0) return null;

    const body_indices_start = payload_index + 1;
    if (body_indices_start + body_len > extra.len) return null;
    return extra[body_indices_start..][0..body_len];
}

/// Extract body indices from a dbg_inline_block instruction
/// Returns null if extraction fails
/// DbgInlineBlock layout in extra: [func: u32, body_len: u32, body_indices...]
fn extractDbgInlineBlockBody(idx: u32, data: []const Data, extra: []const u32) ?[]const u32 {
    if (idx >= data.len) return null;
    const block_data = data[idx];
    const payload_index = block_data.ty_pl.payload;
    if (payload_index + 2 > extra.len) return null;
    // extra[payload_index] = func (InternPool.Index)
    // extra[payload_index + 1] = body_len
    const body_len = extra[payload_index + 1];
    if (body_len == 0) return null;

    const body_indices_start = payload_index + 2;
    if (body_indices_start + body_len > extra.len) return null;
    return extra[body_indices_start..][0..body_len];
}

/// Extract then and else body indices from a cond_br instruction
/// Returns null if extraction fails
fn extractCondBrBodies(cond_br_idx: usize, data: []const Data, extra: []const u32) ?struct { then: []const u32, @"else": []const u32 } {
    if (cond_br_idx >= data.len) return null;
    const cond_br_datum = data[cond_br_idx];
    const cond_br_payload = cond_br_datum.pl_op.payload;
    if (cond_br_payload + 3 > extra.len) return null;

    const then_body_len = extra[cond_br_payload];
    const else_body_len = extra[cond_br_payload + 1];
    // branch_hints at extra[cond_br_payload + 2] - we don't use them

    const then_body_start = cond_br_payload + 3;
    const else_body_start = then_body_start + then_body_len;
    if (else_body_start + else_body_len > extra.len) return null;

    return .{
        .then = extra[then_body_start..][0..then_body_len],
        .@"else" = extra[else_body_start..][0..else_body_len],
    };
}

/// Switch case info for extraction
const SwitchCaseInfo = struct {
    body: []const u32,
    /// Field index if this case matches an enum tag (for union or enum switch)
    field_index: ?u32 = null,
    /// Field type if this case matches a generated union tag
    field_type: ?[]const u8 = null,
    /// First item Ref for this case (used to match switch_dispatch targets)
    first_item: ?Ref = null,
    /// Refs of the values of this case
    items: []const u32 = &.{},
    /// Pairs of refs
    ranges: []const u32 = &.{},
};

/// Result of extracting switch bodies
const SwitchBodies = struct {
    cases: []const SwitchCaseInfo,
    else_body: []const u32,
    /// If switching on a union tag, this is the union operand instruction
    union_operand: ?u32 = null,
};

/// Extract case and else body indices from a switch_br instruction.
/// Also detects if switching on union tag and extracts field indices.
/// Returns null if extraction fails.
fn extractSwitchBrBodies(arena: std.mem.Allocator, ip: *const InternPool, switch_idx: usize, tags: []const Tag, data: []const Data, extra: []const u32) ?SwitchBodies {
    if (switch_idx >= data.len) return null;
    const switch_datum = data[switch_idx];
    const payload_index = switch_datum.pl_op.payload;
    if (payload_index + 2 > extra.len) return null;

    const cases_len = extra[payload_index];
    const else_body_len = extra[payload_index + 1];

    // Check if operand is get_union_tag - if so, this is a union switch
    var union_operand: ?u32 = null;
    const operand_ref = switch_datum.pl_op.operand;
    if (operand_ref.toIndex()) |operand_idx| {
        const operand_idx_u32: u32 = @intFromEnum(operand_idx);
        if (operand_idx_u32 < tags.len and tags[operand_idx_u32] == .get_union_tag) {
            // This is a switch on union tag - get the union operand
            const get_tag_datum = data[operand_idx_u32];
            if (get_tag_datum.ty_op.operand.toIndex()) |union_idx| {
                union_operand = @intFromEnum(union_idx);
            }
        }
    }

    // Calculate branch hints size (packed 10 per u32)
    const hint_bag_count = (cases_len + 1 + 9) / 10; // ceil((cases_len + 1) / 10)
    var extra_index: u32 = payload_index + 2 + @as(u32, @intCast(hint_bag_count));

    // Parse each case
    var cases = arena.alloc(SwitchCaseInfo, cases_len) catch return null;
    for (0..cases_len) |i| {
        if (extra_index + 3 > extra.len) return null;
        const items_len = extra[extra_index];
        const ranges_len = extra[extra_index + 1];
        const body_len = extra[extra_index + 2];
        extra_index += 3;

        // Extract field_index and first_item from first item (for any switch with items)
        var field_index: ?u32 = null;
        var field_type: ?[]const u8 = null;
        var first_item: ?Ref = null;
        if (items_len > 0) {
            // Items are Ref values stored as u32s
            const item_ref: Ref = @enumFromInt(extra[extra_index]);
            first_item = item_ref;
            if (item_ref.toInterned()) |interned_idx| {
                if (extractEnumTagPayload(arena, ip, interned_idx)) |tag_payload| {
                    field_index = tag_payload.field_index;
                    field_type = tag_payload.field_type;
                } else {
                    field_index = extractEnumTagFieldIndex(ip, interned_idx);
                }
            }
        }

        if (extra_index + items_len + ranges_len * 2 > extra.len) return null;
        const items = extra[extra_index..][0..items_len];
        extra_index += items_len;
        const ranges = extra[extra_index..][0 .. ranges_len * 2]; // ranges are pairs
        extra_index += ranges_len * 2;

        // Extract body
        if (extra_index + body_len > extra.len) return null;
        cases[i] = .{ .body = extra[extra_index..][0..body_len], .field_index = field_index, .field_type = field_type, .first_item = first_item, .items = items, .ranges = ranges };
        extra_index += body_len;
    }

    // Extract else body
    if (extra_index + else_body_len > extra.len) return null;
    const else_body = extra[extra_index..][0..else_body_len];

    // Note: We intentionally don't expand else into separate cases for union switches.
    // While it would provide more precise variant tracking, the else body typically
    // contains safety checks with nested cond_br, and sharing the same body across
    // multiple expanded cases causes duplicate function name collisions.
    // Explicit cases get full variant tracking; else cases do not.

    return .{
        .cases = cases,
        .else_body = else_body,
        .union_operand = union_operand,
    };
}

/// Extract the field index from an interned enum tag value
fn extractEnumTagFieldIndex(ip: *const InternPool, interned_idx: InternPool.Index) ?u32 {
    const key = ip.indexToKey(interned_idx);
    if (key != .enum_tag) return null;

    const int_idx = key.enum_tag.int;
    const int_key = ip.indexToKey(int_idx);
    if (int_key != .int) return null;

    return switch (int_key.int.storage) {
        .u64 => |v| @intCast(v),
        .i64 => |v| @intCast(v),
        .big_int => |big| big.toInt(u32) catch null,
    };
}

const EnumTagPayload = struct {
    field_index: u32,
    field_type: []const u8,
};

/// Extract the field index and real payload type from a generated union tag.
fn extractEnumTagPayload(arena: std.mem.Allocator, ip: *const InternPool, interned_idx: InternPool.Index) ?EnumTagPayload {
    const key = ip.indexToKey(interned_idx);
    if (key != .enum_tag) return null;

    const int_idx = key.enum_tag.int;
    const int_key = ip.indexToKey(int_idx);
    if (int_key != .int) return null;

    const field_index: u32 = switch (int_key.int.storage) {
        .u64 => |v| @intCast(v),
        .i64 => |v| @intCast(v),
        .big_int => |big| big.toInt(u32) catch return null,
    };

    const enum_type_idx = key.enum_tag.ty;
    const enum_key = ip.indexToKey(enum_type_idx);
    if (enum_key != .enum_type) return null;

    const union_type_idx = switch (enum_key.enum_type) {
        .generated_union_tag => |union_type| union_type,
        else => return null,
    };
    const loaded_union = ip.loadUnionType(union_type_idx);
    const field_types = loaded_union.field_types.get(ip);
    if (field_index >= field_types.len) return null;

    return .{
        .field_index = field_index,
        .field_type = typeToString(null, null, arena, ip, field_types[field_index]),
    };
}

/// Union tag check info for variant safety
const UnionTagCheck = struct {
    union_inst: usize, // instruction index that holds the union
    field_index: u32, // the variant field being checked
    field_type: []const u8, // generated tag.Type expression for the variant payload
};

/// Check if the condition is a union tag comparison (get_union_tag + cmp_eq).
/// Returns the union instruction and field_index if it's a tag check pattern.
fn getUnionTagCheck(arena: std.mem.Allocator, ip: *const InternPool, condition_idx: usize, tags: []const Tag, data: []const Data) ?UnionTagCheck {
    // Check if condition is cmp_eq
    if (tags[condition_idx] != .cmp_eq) return null;

    const cmp_datum = data[condition_idx];
    const lhs_ref = cmp_datum.bin_op.lhs;
    const rhs_ref = cmp_datum.bin_op.rhs;

    // Check if lhs is get_union_tag (instruction) and rhs is interned enum tag
    const lhs_idx = lhs_ref.toIndex() orelse return null;
    const lhs_idx_u32: u32 = @intFromEnum(lhs_idx);

    if (tags[lhs_idx_u32] != .get_union_tag) return null;

    // Get the union instruction from get_union_tag's operand
    const get_tag_datum = data[lhs_idx_u32];
    const union_ref = get_tag_datum.ty_op.operand;
    const union_idx = union_ref.toIndex() orelse return null;

    // Extract field_index and payload type from rhs interned enum tag
    const interned_idx = rhs_ref.toInterned() orelse return null;
    const tag_payload = extractEnumTagPayload(arena, ip, interned_idx) orelse return null;

    return .{
        .union_inst = @intFromEnum(union_idx),
        .field_index = tag_payload.field_index,
        .field_type = tag_payload.field_type,
    };
}

/// Check if this cond_br is part of the .? (optional unwrap) pattern.
/// The .? operator in debug/safe modes injects a runtime null check:
/// is_non_null + cond_br(call unwrapNull + unreach).
/// We detect this pattern to noop the compiler-injected safety check,
/// allowing our static null detection via optional_payload to work correctly.
///
/// Pattern: condition is is_non_null, else branch contains call to unwrapNull
fn isDotQPattern(ip: *const InternPool, cond_br_idx: usize, tags: []const Tag, data: []const Data, extra: []const u32) bool {
    // 1. Get condition operand from cond_br
    const cond_br_datum = data[cond_br_idx];
    const condition_ref = cond_br_datum.pl_op.operand;
    const condition_idx = condition_ref.toIndex() orelse return false;
    const condition_idx_u32: u32 = @intFromEnum(condition_idx);

    // 2. Check if condition is is_non_null
    if (tags[condition_idx_u32] != .is_non_null) return false;

    // 3. Extract else branch body
    const bodies = extractCondBrBodies(cond_br_idx, data, extra) orelse return false;

    // 4. Check else branch for unwrapNull call
    for (bodies.@"else") |else_idx| {
        const else_tag = tags[else_idx];
        if (else_tag == .call or else_tag == .call_always_tail or
            else_tag == .call_never_tail or else_tag == .call_never_inline)
        {
            const fqn = getCallFqn(ip, data[else_idx]) orelse continue;
            if (std.mem.endsWith(u8, fqn, "unwrapNull")) {
                return true;
            }
        }
    }
    return false;
}

/// Check if this cond_br is part of the remap branch pattern.
/// Detects: call(remap) -> is_non_null -> cond_br
/// Returns the call instruction index if pattern matches, null otherwise.
///
/// Pattern:
/// 1. cond_br condition is is_non_null
/// 2. is_non_null operand is a call instruction
/// 3. call FQN contains "mem.Allocator.remap"
fn isRemapBranchPattern(ip: *const InternPool, cond_br_idx: usize, tags: []const Tag, data: []const Data) ?u32 {
    // 1. Get condition operand from cond_br
    const cond_br_datum = data[cond_br_idx];
    const condition_ref = cond_br_datum.pl_op.operand;
    const condition_idx = condition_ref.toIndex() orelse return null;
    const condition_idx_u32: u32 = @intFromEnum(condition_idx);

    // 2. Check if condition is is_non_null
    if (tags[condition_idx_u32] != .is_non_null) return null;

    // 3. Get is_non_null's operand (should be the remap call)
    const is_non_null_datum = data[condition_idx_u32];
    const call_ref = is_non_null_datum.un_op;
    const call_idx = call_ref.toIndex() orelse return null;
    const call_idx_u32: u32 = @intFromEnum(call_idx);

    // 4. Check if it's a call instruction
    const call_tag = tags[call_idx_u32];
    if (call_tag != .call and call_tag != .call_always_tail and
        call_tag != .call_never_tail and call_tag != .call_never_inline)
    {
        return null;
    }

    // 5. Check if FQN contains "mem.Allocator.remap"
    const fqn = getCallFqn(ip, data[call_idx_u32]) orelse return null;
    if (std.mem.indexOf(u8, fqn, "mem.Allocator.remap") == null) return null;

    return call_idx_u32;
}

/// Check if cmp_eq at idx is part of a union tag safety check pattern.
/// Zig generates this pattern before union field assignment to check the variant:
/// get_union_tag + cmp_eq + cond_br(call inactiveUnionField + unreach).
/// We detect this pattern to noop the cmp_eq, allowing assignment to undefined unions.
///
/// Pattern:
/// 1. cmp_eq where LHS is from get_union_tag
/// 2. cmp_eq result is used by a cond_br
/// 3. cold branch of cond_br calls inactiveUnionField
fn isUnionTagSafetyPattern(ip: *const InternPool, idx: usize, tags: []const Tag, data: []const Data, extra: []const u32) bool {
    // 1. Check if this is cmp_eq
    if (tags[idx] != .cmp_eq) return false;

    // 2. Check if LHS is from get_union_tag
    const cmp_datum = data[idx];
    const lhs_ref = cmp_datum.bin_op.lhs;
    const lhs_idx = lhs_ref.toIndex() orelse return false;
    const lhs_idx_u32: u32 = @intFromEnum(lhs_idx);

    if (tags[lhs_idx_u32] != .get_union_tag) return false;

    // 3. Look forward for a cond_br that uses this cmp_eq's result
    const cmp_idx: Air.Inst.Index = @enumFromInt(idx);
    const cmp_ref = cmp_idx.toRef();
    for (idx + 1..tags.len) |search_idx| {
        const search_tag = tags[search_idx];
        if (search_tag == .cond_br) {
            const cond_br_datum = data[search_idx];
            const condition_ref = cond_br_datum.pl_op.operand;

            // Check if this cond_br uses our cmp_eq result
            if (condition_ref == cmp_ref) {
                // 4. Check if cold branch calls inactiveUnionField
                const bodies = extractCondBrBodies(search_idx, data, extra) orelse return false;

                for (bodies.@"else") |else_idx| {
                    const else_tag = tags[else_idx];
                    if (else_tag == .call or else_tag == .call_always_tail or
                        else_tag == .call_never_tail or else_tag == .call_never_inline)
                    {
                        const fqn = getCallFqn(ip, data[else_idx]) orelse continue;
                        if (std.mem.endsWith(u8, fqn, "inactiveUnionField")) {
                            return true;
                        }
                    }
                }
                return false; // Found cond_br using our result but no inactiveUnionField
            }
        }
    }
    return false;
}

/// Generate Zig source code for a function from AIR instructions using worklist algorithm.
/// This processes the main function and any nested conditionals, outputting branch functions
/// first (so they're in scope) followed by the main function.
pub fn generateFunction(func_index: u32, fqn: []const u8, fn_info: *const FnInfo, base_line: u32, file_path: []const u8) []u8 {
    if (fn_info.tags.len == 0) @panic("function with no instructions encountered");
    var with_loops = fn_info.*;
    with_loops.counted = findCountedLoops(fn_info);
    if (fn_info.zcu != null) { // unit tests have no complete bodies
        const main_index = fn_info.extra[0];
        findOpenBlocks(&with_loops, fn_info.extra[main_index + 1 ..][0..fn_info.extra[main_index]], &.{});
    }
    const info: *const FnInfo = &with_loops;

    // Count args and build parameter list (only for full functions)
    // buildParamList returns ", _: []const Src" or ", args: []const Src"
    const arg_count = countArgs(info.tags);
    const params = buildParamList(info.arena, arg_count);

    // Worklist of functions to generate
    var worklist: std.ArrayListUnmanaged(FunctionGen) = .empty;
    // Output: generated functions (sub functions first, main last)
    var sub_functions: std.ArrayListUnmanaged([]const u8) = .empty;
    var sub_functions_len: usize = 0;

    // Start with the main function
    worklist.append(info.arena, .{ .full = .{ .func_index = func_index } }) catch @panic("out of memory");

    var main_function: []const u8 = "";

    while (worklist.items.len > 0) {
        const item = worklist.pop().?;
        // Generate this function
        const func_str = generateOneFunction(
            info,
            item,
            func_index,
            fqn,
            params,
            file_path,
            base_line,
            &worklist,
        );

        switch (item) {
            .full => {
                main_function = func_str;
            },
            .sub => {
                sub_functions.append(info.arena, func_str) catch @panic("out of memory");
                sub_functions_len += func_str.len;
            },
        }
    }

    // Combine: sub functions first, then main function
    if (sub_functions_len == 0) {
        // No sub functions - just copy main to persistent allocator
        const result = clr_allocator.allocator().alloc(u8, main_function.len) catch @panic("out of memory");
        @memcpy(result, main_function);
        return result;
    }

    const total_len = sub_functions_len + main_function.len;
    const result = clr_allocator.allocator().alloc(u8, total_len) catch @panic("out of memory");
    var pos: usize = 0;

    // Sub functions first
    for (sub_functions.items) |func| {
        @memcpy(result[pos..][0..func.len], func);
        pos += func.len;
    }

    // Main function last
    @memcpy(result[pos..][0..main_function.len], main_function);

    return result;
}

/// All instruction indices, in the order in which a full function emits them: the body in execution
/// order, with the bodies of blocks inlined, and the others, which become noops, before the first
/// body instruction with a higher index. Indices alone don't give the execution order: the compiler
/// expands some instructions into blocks in place, and appends the instructions of the expansion.
fn emissionOrder(info: *const FnInfo, body_set: *const std.AutoHashMapUnmanaged(u32, void)) []const u32 {
    var order: std.ArrayListUnmanaged(u32) = .empty;
    var next_noop: u32 = 0;

    const Frame = struct { body: []const u32, pos: usize = 0 };
    var frames: std.ArrayListUnmanaged(Frame) = .empty;
    const main_index = info.extra[0];
    frames.append(info.arena, .{ .body = info.extra[main_index + 1 ..][0..info.extra[main_index]] }) catch @panic("out of memory");

    while (frames.items.len > 0) {
        const frame = &frames.items[frames.items.len - 1];
        if (frame.pos == frame.body.len) {
            _ = frames.pop();
            continue;
        }
        const idx = frame.body[frame.pos];
        frame.pos += 1;

        while (next_noop < idx) : (next_noop += 1) {
            if (!body_set.contains(next_noop)) order.append(info.arena, next_noop) catch @panic("out of memory");
        }
        order.append(info.arena, idx) catch @panic("out of memory");

        // Blocks can be empty
        if (inlinedBody(info, idx)) |body| frames.append(info.arena, .{ .body = body }) catch @panic("out of memory");
    }
    while (next_noop < info.tags.len) : (next_noop += 1) {
        if (!body_set.contains(next_noop)) order.append(info.arena, next_noop) catch @panic("out of memory");
    }
    return order.items;
}

/// What to skip if a path ends at a check for null or an error because it is known that there is no
/// value, see `Inst.null_check_br`.
const Skip = union(enum) {
    /// Another path reaches the code after the check
    nothing,
    /// The rest of this block, whose end another path reaches
    rest_of_block: u32,
    /// The rest of the generated function. In a sub function, `jumped_before` says that an earlier
    /// path left it for the end of a block around it.
    rest_of_function: struct { jumped_before: bool },
};

/// Whether a function can end without returning, itself or in a function that it calls, and the analyzer
/// sees every way in which it returns.
/// Errors returned by `try` and returns without a safety check aren't followed.
pub fn _canEndProgram(tags: []const Tag) bool {
    var ends = false;
    for (tags) |tag| switch (tag) {
        .unreach, .call, .call_always_tail, .call_never_tail, .call_never_inline => ends = true,
        .ret, .@"try", .try_cold, .try_ptr, .try_ptr_cold => return false,
        else => {},
    };
    return ends;
}

/// How branches can end, and what to skip then.
const BranchSkips = struct {
    /// `Inst.BranchEnd` of each branch, in the order of the branch functions
    ends: []const BranchEnd,
    /// If every branch ended
    left: ?Skip,
    /// If only the branches that go on are left
    jumped: ?Skip,
};

/// What to skip if only one branch runs.
const KnownSkips = struct {
    /// If the branch ended
    left: Skip,
    /// If it goes on, for each branch that can be the one
    after: []const Skip,
    /// `Inst.BranchEnd` of each branch, in the order of the branch functions
    ends: []const BranchEnd,
};

/// Larger switches run every case. The code that is generated for each takes time to compile.
const max_known_cases = 16;

/// Whether lib/ can know the value of an integer or boolean. It only tracks fields of structs, so this
/// leaves out what is loaded from other variables, which most conditions are.
fn canBeKnown(info: *const FnInfo, inst: u32) bool {
    const datum = info.data[inst];
    return switch (info.tags[inst]) {
        .load => {
            if (datum.ty_op.operand == .none) return false; // only in unit tests
            const pointer = datum.ty_op.operand.toIndex() orelse return false; // a global
            return info.tags[@intFromEnum(pointer)] != .alloc;
        },
        .agg_field_val => true,
        .arg, .call, .call_always_tail, .call_never_tail, .call_never_inline => true,
        .block => datum.ty_pl.ty.toIntern() == .bool_type, // `and` or `or`
        .not, .int_cast, .int_cast_safe => operandCanBeKnown(info, datum.ty_op.operand),
        // Operands of comparisons are cast to integers
        .bit_cast, .bit_cast_safe => info.ip.isIntegerType(datum.ty_op.ty.toIntern()) and operandCanBeKnown(info, datum.ty_op.operand),
        .cmp_eq, .cmp_neq, .cmp_lt, .cmp_lte, .cmp_gt, .cmp_gte, .add, .add_safe, .sub, .sub_safe => {
            return operandCanBeKnown(info, datum.bin_op.lhs) and operandCanBeKnown(info, datum.bin_op.rhs);
        },
        else => false,
    };
}

fn operandCanBeKnown(info: *const FnInfo, operand: Ref) bool {
    if (operand == .none) return false; // no value
    if (operand.toInterned()) |value| return intValue(info.ip, value) != null;
    const inst = operand.toIndex() orelse return false; // no value
    return canBeKnown(info, @intFromEnum(inst));
}

/// The values of each case as `[]const []const [2]i64`. Null if some aren't known integers.
fn knownCasesString(info: *const FnInfo, bodies: SwitchBodies) ?[]const u8 {
    const arena = info.arena;
    var result: []const u8 = "&.{";
    for (bodies.cases) |case| {
        var ranges: []const u8 = "";
        for (case.items) |item| {
            const value = intValueOfRef(info, item) orelse return null;
            ranges = clr_allocator.allocPrint(arena, "{s} .{{ {d}, {d} }},", .{ ranges, value, value }, ranges.len + 64);
        }
        for (0..case.ranges.len / 2) |i| {
            const first = intValueOfRef(info, case.ranges[2 * i]) orelse return null;
            const last = intValueOfRef(info, case.ranges[2 * i + 1]) orelse return null;
            ranges = clr_allocator.allocPrint(arena, "{s} .{{ {d}, {d} }},", .{ ranges, first, last }, ranges.len + 64);
        }
        result = clr_allocator.allocPrint(arena, "{s} &.{{{s} }},", .{ result, ranges }, result.len + ranges.len + 64);
    }
    if (bodies.else_body.len > 0) result = clr_allocator.allocPrint(arena, "{s} &.{{}},", .{result}, result.len + 64);
    return clr_allocator.allocPrint(arena, "{s} }}", .{result}, result.len + 64);
}

fn intValueOfRef(info: *const FnInfo, raw: u32) ?i64 {
    const ref: Ref = @enumFromInt(raw);
    return intValue(info.ip, ref.toInterned() orelse return null); // not a constant
}

/// Same as `Inst.BranchEnd`
const BranchEnd = enum { goes_on, may_end, ends };

/// Finds what to skip after the null checks, branches and calls of a generated function.
const NullChecks = struct {
    info: *const FnInfo,
    /// The instructions of the generated function
    body: []const u32,
    /// Also those inside of others. The compiler leaves instructions behind that aren't in any body.
    all: Set = .empty,
    /// The block that directly contains an instruction, if it is in one
    parents: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    const Set = std.AutoHashMapUnmanaged(u32, void);

    fn init(info: *const FnInfo, body: []const u32) NullChecks {
        var self: NullChecks = .{ .info = info, .body = body };
        self.addAll(&self.all, body);
        self.addParents(body, null);
        return self;
    }

    fn addParents(self: *NullChecks, body: []const u32, block: ?u32) void {
        for (body) |idx| {
            if (block) |parent| self.parents.put(self.info.arena, idx, parent) catch @panic("out of memory");
            if (inlinedBody(self.info, idx)) |inner| self.addParents(inner, idx);
        }
    }

    /// Null if this isn't a check for null or an error. No branch simply continues after a check: it
    /// jumps, returns or reaches `.unreach`, e.g. after exiting the program.
    fn skipAfter(self: *const NullChecks, cond_br: u32) ?Skip {
        const info = self.info;
        const condition = info.data[cond_br].pl_op.operand.toIndex() orelse return null; // a constant
        const bodies = extractCondBrBodies(cond_br, info.data, info.extra) orelse return null;
        const for_null, const for_value = switch (info.tags[@intFromEnum(condition)]) {
            .is_non_null, .is_non_err => .{ bodies.@"else", bodies.then },
            .is_null => .{ bodies.then, bodies.@"else" },
            else => return null, // checks something else
        };

        var skipped: Set = .empty;
        self.addAll(&skipped, for_value);
        return self.skipOthers(cond_br, &skipped, for_null);
    }

    /// Like `skipRest`, for an instruction with branches. Nothing in its block comes after it.
    fn skipOthers(self: *const NullChecks, inst: u32, skipped: *Set, other_branch: []const u32) Skip {
        const skip = self.skipRest(inst, skipped, other_branch);
        if (skip == .rest_of_block and skip.rest_of_block == self.parents.get(inst).?) return .nothing;
        return skip;
    }

    /// What to skip after a `cond_br` or `switch_br` if its branches turn out to end. Null if none of them can,
    /// or if that changes nothing. The other cases are left to `skipAfter`.
    fn skipAfterBranches(self: *const NullChecks, inst: u32) ?BranchSkips {
        const info = self.info;
        const arena = info.arena;
        var bodies: std.ArrayListUnmanaged([]const u32) = .empty;
        var with_value: ?usize = null;
        switch (info.tags[inst]) {
            .cond_br => {
                if (info.counted.byCondBr(inst) != null) return null; // it is known which branch runs
                const branches = extractCondBrBodies(inst, info.data, info.extra) orelse return null;
                bodies.appendSlice(arena, &.{ branches.then, branches.@"else" }) catch @panic("out of memory");
                if (info.data[inst].pl_op.operand.toIndex()) |condition| with_value = switch (info.tags[@intFromEnum(condition)]) {
                    .is_non_null, .is_non_err => 0,
                    .is_null => 1,
                    else => null, // checks something else
                };
            },
            .switch_br => {
                const branches = extractSwitchBrBodies(arena, info.ip, inst, info.tags, info.data, info.extra) orelse return null;
                for (branches.cases) |case| bodies.append(arena, case.body) catch @panic("out of memory");
                if (branches.else_body.len > 0) bodies.append(arena, branches.else_body) catch @panic("out of memory");
            },
            else => return null, // has no branches
        }

        const ends = arena.alloc(BranchEnd, bodies.items.len) catch @panic("out of memory");
        for (bodies.items, ends) |body, *end| end.* = branchEnd(info, body);
        if (std.mem.indexOfScalar(BranchEnd, ends, .may_end) == null) return null;

        // The branch with the value also ends if there is none
        const goes_on = for (ends, 0..) |end, i| {
            if (end == .goes_on and i != with_value) break true;
        } else false;
        var result: BranchSkips = .{ .ends = ends, .left = null, .jumped = null };
        if (!goes_on) {
            var skipped: Set = .empty;
            for (bodies.items) |body| self.addAll(&skipped, body);
            result.left = self.skipOthers(inst, &skipped, &.{});
        }
        if (with_value) |value| {
            if (ends[1 - value] != .ends) result.jumped = self.skipAfter(inst);
        } else if (goes_on) {
            var skipped: Set = .empty;
            for (bodies.items, ends) |body, end| if (end != .goes_on) self.addAll(&skipped, body);
            result.jumped = self.skipOthers(inst, &skipped, &.{});
        }
        // The others go on right after the branches
        if (result.left == null and result.jumped.? == .nothing) return null;
        return result;
    }

    /// What to skip after a `cond_br` or `switch_br` whose condition turns out to be known, so that only one
    /// branch runs. Null if lib/ can't know it.
    fn skipAfterKnown(self: *const NullChecks, inst: u32) ?KnownSkips {
        const info = self.info;
        const arena = info.arena;
        switch (info.tags[inst]) {
            .cond_br, .switch_br => {},
            else => return null, // has no branches
        }
        const condition = info.data[inst].pl_op.operand.toIndex() orelse return null; // a constant
        var bodies: std.ArrayListUnmanaged([]const u32) = .empty;
        switch (info.tags[inst]) {
            .cond_br => {
                if (info.counted.byCondBr(inst) != null) return null; // has its own way to tell which branch runs
                if (!canBeKnown(info, @intFromEnum(condition))) return null;
                const branches = extractCondBrBodies(inst, info.data, info.extra) orelse return null;
                bodies.appendSlice(arena, &.{ branches.then, branches.@"else" }) catch @panic("out of memory");
            },
            .switch_br => {
                if (!canBeKnown(info, @intFromEnum(condition))) return null;
                const branches = extractSwitchBrBodies(arena, info.ip, inst, info.tags, info.data, info.extra) orelse return null;
                if (branches.cases.len > max_known_cases or knownCasesString(info, branches) == null) return null;
                for (branches.cases) |case| bodies.append(arena, case.body) catch @panic("out of memory");
                if (branches.else_body.len > 0) bodies.append(arena, branches.else_body) catch @panic("out of memory");
            },
            else => unreachable, // checked above
        }
        if (bodies.items.len == 0) return null;

        const after = arena.alloc(Skip, bodies.items.len) catch @panic("out of memory");
        for (after, 0..) |*skip, taken| {
            var skipped: Set = .empty;
            for (bodies.items, 0..) |body, i| if (i != taken) self.addAll(&skipped, body);
            skip.* = self.skipOthers(inst, &skipped, bodies.items[taken]);
        }
        var skipped: Set = .empty;
        for (bodies.items) |body| self.addAll(&skipped, body);
        const ends = arena.alloc(BranchEnd, bodies.items.len) catch @panic("out of memory");
        for (bodies.items, ends) |body, *end| end.* = branchEnd(info, body);
        return .{ .left = self.skipOthers(inst, &skipped, &.{}), .after = after, .ends = ends };
    }

    fn branchEnd(info: *const FnInfo, body: []const u32) BranchEnd {
        const inside: NullChecks = .init(info, body);
        if (!inside.jumpsOut(&.empty)) return .ends;
        if (returnsAtEnd(info, body)) return .goes_on; // on the paths that jumped out before
        var it = inside.all.keyIterator();
        while (it.next()) |idx| switch (info.tags[idx.*]) {
            .call, .call_always_tail, .call_never_tail, .call_never_inline => if (!isDebugCall(info.ip, info.data[idx.*])) return .may_end,
            .ret, .ret_safe, .ret_load, .unreach => return .may_end,
            else => {},
        };
        return .goes_on;
    }

    /// Whether the body returns outside of its own branches.
    fn returnsAtEnd(info: *const FnInfo, body: []const u32) bool {
        for (body) |idx| {
            switch (info.tags[idx]) {
                .ret, .ret_safe, .ret_load => return true,
                else => {},
            }
            if (inlinedBody(info, idx)) |inner| if (returnsAtEnd(info, inner)) return true;
        }
        return false;
    }

    /// What to skip after a call if the function turns out not to return. Null if that can't be told
    /// from the call, or if the compiler already knows it.
    fn skipAfterCall(self: *const NullChecks, call: u32) ?Skip {
        const info = self.info;
        if (info.data[call].pl_op.operand.toInterned() == null) return null; // through a function pointer
        if (isDebugCall(info.ip, info.data[call])) return null; // isn't analyzed
        if (isHashMapHeaderFqn(getCallFqn(info.ip, info.data[call]) orelse "")) return null; // same
        const siblings = if (self.parents.get(call)) |block| inlinedBody(info, block).? else self.body;
        const position = std.mem.indexOfScalar(u32, siblings, call).?;
        if (info.tags[siblings[position + 1]] == .unreach) return null; // a body never ends in a call
        var skipped: Set = .empty;
        return self.skipRest(call, &skipped, &.{});
    }

    /// Finds the code that only a path past `from` reaches. `skipped` has what else isn't run then.
    /// `other_branch` tells itself whether it jumps.
    fn skipRest(self: *const NullChecks, from: u32, skipped: *Set, other_branch: []const u32) Skip {
        const info = self.info;
        var current = from;
        while (self.parents.get(current)) |block| {
            const siblings = inlinedBody(info, block).?; // it contains `current`
            const position = std.mem.indexOfScalar(u32, siblings, current).?;
            self.addAll(skipped, siblings[position + 1 ..]);
            if (self.isReached(block, skipped)) return .{ .rest_of_block = block };
            current = block;
        }
        const position = std.mem.indexOfScalar(u32, self.body, current).?;
        self.addAll(skipped, self.body[position + 1 ..]);
        self.addAll(skipped, other_branch);
        return .{ .rest_of_function = .{ .jumped_before = self.jumpsOut(skipped) } };
    }

    /// Whether something that isn't skipped jumps to the end of the block.
    fn isReached(self: *const NullChecks, block: u32, skipped: *const Set) bool {
        if (self.info.open_blocks.contains(block)) return true; // `Inst.close_block` finds out
        var it = self.all.keyIterator();
        while (it.next()) |idx| {
            if (self.info.tags[idx.*] == .br and self.target(idx.*) == block and !skipped.contains(idx.*)) return true;
        }
        return false;
    }

    /// Whether something that isn't skipped jumps to the end of a block around the generated function.
    /// Loops collect the paths that leave them or end a run themselves, so those don't count.
    fn jumpsOut(self: *const NullChecks, skipped: *const Set) bool {
        var it = self.all.keyIterator();
        while (it.next()) |idx| {
            if (self.info.tags[idx.*] != .br or skipped.contains(idx.*)) continue;
            const block = self.target(idx.*);
            if (self.all.contains(block) or self.info.tags[block + 1] == .loop) continue;
            if (self.info.open_blocks.contains(block)) continue; // same
            const ends_run = for (self.info.counted.loops.items) |counted| {
                if (counted.block == block) break true;
            } else false;
            if (!ends_run) return true;
        }
        return false;
    }

    fn target(self: *const NullChecks, br: u32) u32 {
        return @intFromEnum(self.info.data[br].br.block_inst);
    }

    /// Add instructions and everything inside of them. The bodies of `try` aren't analyzed.
    fn addAll(self: *const NullChecks, set: *Set, body: []const u32) void {
        const info = self.info;
        for (body) |idx| {
            set.put(info.arena, idx, {}) catch @panic("out of memory");
            switch (info.tags[idx]) {
                .block, .dbg_inline_block => if (inlinedBody(info, idx)) |inner| self.addAll(set, inner),
                .loop => if (extractBlockBody(idx, info.data, info.extra)) |inner| self.addAll(set, inner),
                .cond_br => if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                    self.addAll(set, bodies.then);
                    self.addAll(set, bodies.@"else");
                },
                .switch_br, .loop_switch_br => if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                    for (bodies.cases) |case| self.addAll(set, case.body);
                    self.addAll(set, bodies.else_body);
                },
                else => {}, // has no body
            }
        }
    }
};

/// The body of a block, which is generated in place. Null for other instructions and empty blocks.
fn inlinedBody(info: *const FnInfo, idx: u32) ?[]const u32 {
    return switch (info.tags[idx]) {
        .block => extractBlockBody(idx, info.data, info.extra),
        .dbg_inline_block => extractDbgInlineBlockBody(idx, info.data, info.extra),
        else => null,
    };
}

/// Generate a single function (full or sub) using backwards walk + stack approach
fn generateOneFunction(
    info: *const FnInfo,
    item: FunctionGen,
    func_index: u32,
    fqn: []const u8,
    params: []const u8,
    file_path: []const u8,
    base_line: u32,
    worklist: *std.ArrayListUnmanaged(FunctionGen),
) []const u8 {
    // Build body_set: the set of instruction indices that are in this function's body.
    // Instructions not in this set get noop (they're unreferenced/internal structures).
    // We iteratively expand to include block bodies (blocks are inlined, not separate functions).
    var body_set: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var pending: std.ArrayListUnmanaged(u32) = .empty;

    // Start with initial body indices
    switch (item) {
        .full => {
            // Main body from extra data (mirrors Air.getMainBody())
            // extra[0] = block_index, points to Block structure
            // Block structure: body_len (u32), followed by body_len instruction indices
            const block_index = info.extra[0];
            const body_len = info.extra[block_index];
            for (info.extra[block_index + 1 ..][0..body_len]) |body_idx| {
                pending.append(info.arena, body_idx) catch @panic("out of memory");
            }
        },
        .sub => |s| {
            // Sub-function body indices passed from parent
            for (s.body_indices) |body_idx| {
                pending.append(info.arena, body_idx) catch @panic("out of memory");
            }
        },
    }

    // Process pending indices, expanding block bodies as we find them
    while (pending.items.len > 0) {
        const idx = pending.pop().?;
        if (body_set.contains(idx)) continue;
        body_set.put(info.arena, idx, {}) catch @panic("out of memory");

        // If this is a block or dbg_inline_block, add its body to pending (blocks are inlined)
        if (info.tags[idx] == .block) {
            if (extractBlockBody(idx, info.data, info.extra)) |block_body| {
                for (block_body) |body_idx| {
                    pending.append(info.arena, body_idx) catch @panic("out of memory");
                }
            }
        } else if (info.tags[idx] == .dbg_inline_block) {
            if (extractDbgInlineBlockBody(idx, info.data, info.extra)) |block_body| {
                for (block_body) |body_idx| {
                    pending.append(info.arena, body_idx) catch @panic("out of memory");
                }
            }
        }
    }

    // Pre-scan for remap patterns: call(remap) -> is_non_null -> cond_br
    // Build maps: cond_br_idx -> call_idx, and indices_to_noop = {call_idx, is_non_null_idx}
    var remap_pattern_map: std.AutoHashMapUnmanaged(u32, u32) = .empty; // cond_br_idx -> call_idx
    var remap_noop_indices: std.AutoHashMapUnmanaged(u32, void) = .empty; // call and is_non_null indices to noop

    // Scan body_set for cond_br instructions that match remap pattern
    var body_iter = body_set.keyIterator();
    while (body_iter.next()) |idx_ptr| {
        const idx = idx_ptr.*;
        if (info.tags[idx] == .cond_br) {
            if (isRemapBranchPattern(info.ip, idx, info.tags, info.data)) |call_idx| {
                // Found remap pattern! Get is_non_null index too
                const cond_br_datum = info.data[idx];
                const condition_ref = cond_br_datum.pl_op.operand;
                const is_non_null_idx: u32 = @intFromEnum(condition_ref.toIndex().?);

                // Store mapping and noop indices
                remap_pattern_map.put(info.arena, idx, call_idx) catch @panic("out of memory");
                remap_noop_indices.put(info.arena, call_idx, {}) catch @panic("out of memory");
                remap_noop_indices.put(info.arena, is_non_null_idx, {}) catch @panic("out of memory");
            }
        }
    }

    // Stack for instruction data (will be reversed)
    const InstrData = struct {
        idx: u32,
        tag: Tag,
        datum: Data,
        is_noop: bool,
        is_dotq_pattern: bool = false, // For dotQ pattern cond_br: generate Inst.apply instead of Inst.cond_br
        remap_call_idx: ?u32 = null, // For remap pattern: the call instruction index
    };
    var stack: std.ArrayListUnmanaged(InstrData) = .empty;

    // For full functions: iterate ALL indices 0..tags.len, emit noop for non-body indices
    // For sub functions: only iterate body indices (no noops needed outside body)
    switch (item) {
        .full => {
            const order = emissionOrder(info, &body_set);
            var i: usize = order.len;
            while (i > 0) {
                i -= 1;
                const idx = order[i];

                if (!body_set.contains(idx)) {
                    // Not in body - emit noop
                    stack.append(info.arena, .{ .idx = idx, .tag = undefined, .datum = undefined, .is_noop = true }) catch @panic("out of memory");
                    continue;
                }

                // Check if this index is part of a remap pattern (call or is_non_null)
                // These should be noops since remap_branch handles them
                if (remap_noop_indices.contains(idx)) {
                    stack.append(info.arena, .{ .idx = idx, .tag = undefined, .datum = undefined, .is_noop = true }) catch @panic("out of memory");
                    continue;
                }

                const tag = info.tags[idx];
                const datum = info.data[idx];

                // Check for cond_br - add branches to worklist (unless it's a dotQ pattern)
                var is_dotq_noop = false;
                var remap_call_idx: ?u32 = null;
                if (tag == .cond_br) {
                    if (remap_pattern_map.get(idx)) |call_idx| {
                        // Remap pattern: add branches with remap tags (they'll be called from remap_branch)
                        remap_call_idx = call_idx;
                        if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .remap_true = .{ .call_idx = call_idx } },
                                .body_indices = bodies.then,
                            } }) catch @panic("out of memory");
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .remap_false = .{ .call_idx = call_idx } },
                                .body_indices = bodies.@"else",
                            } }) catch @panic("out of memory");
                        }
                    } else if (isDotQPattern(info.ip, idx, info.tags, info.data, info.extra)) {
                        // .? pattern detected at TOP LEVEL - mark as noop to NOT narrow state.
                        // Top-level .? on an ambiguous optional should still error.
                        // (For nested .? inside cond_br branches, see .sub case which generates inline cond_br)
                        is_dotq_noop = true;
                    } else if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .cond_br_true,
                            .body_indices = bodies.then,
                        } }) catch @panic("out of memory");
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .cond_br_false,
                            .body_indices = bodies.@"else",
                        } }) catch @panic("out of memory");
                    }
                }

                // Check for switch_br - add all cases to worklist
                if (tag == .switch_br) {
                    if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                        const has_else = bodies.else_body.len > 0;
                        const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                        // Add each case
                        for (bodies.cases, 0..) |case, case_idx| {
                            // Build union_tag info if this is a union switch
                            const union_tag: ?UnionTagCheck = if (bodies.union_operand != null and case.field_index != null and case.field_type != null)
                                .{ .union_inst = bodies.union_operand.?, .field_index = case.field_index.?, .field_type = case.field_type.? }
                            else
                                null;
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .switch_case = .{
                                    .case_index = @intCast(case_idx),
                                    .num_cases = num_cases,
                                    .union_tag = union_tag,
                                } },
                                .body_indices = case.body,
                            } }) catch @panic("out of memory");
                        }
                        // Add else case only if not expanded into specific cases
                        if (has_else) {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .switch_case = .{
                                    .case_index = @intCast(bodies.cases.len),
                                    .num_cases = num_cases,
                                    .union_tag = null,
                                } },
                                .body_indices = bodies.else_body,
                            } }) catch @panic("out of memory");
                        }
                    }
                }

                // Check for loop_switch_br - add all cases to worklist (similar to switch_br)
                if (tag == .loop_switch_br) {
                    if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                        const has_else = bodies.else_body.len > 0;
                        const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                        // Add each case
                        for (bodies.cases, 0..) |case, case_idx| {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .loop_switch_case = .{
                                    .case_index = @intCast(case_idx),
                                    .num_cases = num_cases,
                                    .loop_switch_inst = idx,
                                } },
                                .body_indices = case.body,
                            } }) catch @panic("out of memory");
                        }
                        // Add else case
                        if (has_else) {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .loop_switch_case = .{
                                    .case_index = @intCast(bodies.cases.len),
                                    .num_cases = num_cases,
                                    .loop_switch_inst = idx,
                                } },
                                .body_indices = bodies.else_body,
                            } }) catch @panic("out of memory");
                        }
                    }
                }

                // Check for loop - add loop body to worklist
                // Loop uses the same Block payload structure as block
                if (tag == .loop) {
                    if (extractBlockBody(idx, info.data, info.extra)) |body| {
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .loop_body,
                            .body_indices = body,
                        } }) catch @panic("out of memory");
                    }
                }

                // Check for union tag safety pattern (cmp_eq in get_union_tag + cmp_eq + cond_br pattern)
                // Noop these to avoid false positives when assigning to undefined unions
                const is_union_tag_safety = tag == .cmp_eq and
                    isUnionTagSafetyPattern(info.ip, idx, info.tags, info.data, info.extra);

                stack.append(info.arena, .{ .idx = idx, .tag = tag, .datum = datum, .is_noop = is_dotq_noop or is_union_tag_safety, .is_dotq_pattern = false, .remap_call_idx = remap_call_idx }) catch @panic("out of memory");
            }
        },
        .sub => |sub_item| {
            // For sub functions, only process body_set indices (which includes block expansions)
            // No noops needed - parent function handles indices outside our body

            // Build block_body_map: block_idx -> body_indices
            // Build block_body_set: set of all body indices (to exclude from main iteration)
            // IMPORTANT: Recursively extract block bodies so nested blocks are also in the map
            var block_body_map: std.AutoHashMapUnmanaged(u32, []const u32) = .empty;
            var block_body_set: std.AutoHashMapUnmanaged(u32, void) = .empty;

            // Use a pending list to recursively process nested blocks (both block and dbg_inline_block)
            var pending_blocks: std.ArrayListUnmanaged(u32) = .empty;
            var body_it = body_set.iterator();
            while (body_it.next()) |entry| {
                const bidx = entry.key_ptr.*;
                if (info.tags[bidx] == .block or info.tags[bidx] == .dbg_inline_block) {
                    pending_blocks.append(info.arena, bidx) catch @panic("out of memory");
                }
            }

            // Process all blocks recursively (both block and dbg_inline_block)
            while (pending_blocks.items.len > 0) {
                const bidx = pending_blocks.pop().?;
                if (block_body_map.contains(bidx)) continue; // Already processed

                // Extract body based on block type
                const body_opt: ?[]const u32 = if (info.tags[bidx] == .block)
                    extractBlockBody(bidx, info.data, info.extra)
                else if (info.tags[bidx] == .dbg_inline_block)
                    extractDbgInlineBlockBody(bidx, info.data, info.extra)
                else
                    null;

                if (body_opt) |body| {
                    block_body_map.put(info.arena, bidx, body) catch @panic("out of memory");
                    for (body) |body_idx| {
                        block_body_set.put(info.arena, body_idx, {}) catch @panic("out of memory");
                        // If this body index is itself a block, add it to pending
                        if (info.tags[body_idx] == .block or info.tags[body_idx] == .dbg_inline_block) {
                            pending_blocks.append(info.arena, body_idx) catch @panic("out of memory");
                        }
                    }
                }
            }

            // The bodies of blocks are inlined with their blocks, so only the sub function's own body is
            // left. The stack reverses it again.
            var body_pos = sub_item.body_indices.len;
            while (body_pos > 0) {
                body_pos -= 1;
                const idx = sub_item.body_indices[body_pos];
                const tag = info.tags[idx];
                const datum = info.data[idx];

                // Check for nested cond_br (unless it's a .? pattern)
                var is_dotq_pattern = false;
                if (tag == .cond_br) {
                    if (isDotQPattern(info.ip, idx, info.tags, info.data, info.extra)) {
                        // .? pattern detected - still generate cond_br for null_safety narrowing,
                        // but skip branch function generation (they just call unwrapNull + unreach)
                        is_dotq_pattern = true;
                    } else if (extractCondBrBodies(idx, info.data, info.extra)) |bodies| {
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .cond_br_true,
                            .body_indices = bodies.then,
                        } }) catch @panic("out of memory");
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .cond_br_false,
                            .body_indices = bodies.@"else",
                        } }) catch @panic("out of memory");
                    }
                }

                // Check for nested switch_br
                if (tag == .switch_br) {
                    if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                        const has_else = bodies.else_body.len > 0;
                        const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                        for (bodies.cases, 0..) |case, case_idx| {
                            const union_tag: ?UnionTagCheck = if (bodies.union_operand != null and case.field_index != null and case.field_type != null)
                                .{ .union_inst = bodies.union_operand.?, .field_index = case.field_index.?, .field_type = case.field_type.? }
                            else
                                null;
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .switch_case = .{
                                    .case_index = @intCast(case_idx),
                                    .num_cases = num_cases,
                                    .union_tag = union_tag,
                                } },
                                .body_indices = case.body,
                            } }) catch @panic("out of memory");
                        }
                        if (has_else) {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .switch_case = .{
                                    .case_index = @intCast(bodies.cases.len),
                                    .num_cases = num_cases,
                                    .union_tag = null,
                                } },
                                .body_indices = bodies.else_body,
                            } }) catch @panic("out of memory");
                        }
                    }
                }

                // Check for nested loop_switch_br
                if (tag == .loop_switch_br) {
                    if (extractSwitchBrBodies(info.arena, info.ip, idx, info.tags, info.data, info.extra)) |bodies| {
                        const has_else = bodies.else_body.len > 0;
                        const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                        for (bodies.cases, 0..) |case, case_idx| {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .loop_switch_case = .{
                                    .case_index = @intCast(case_idx),
                                    .num_cases = num_cases,
                                    .loop_switch_inst = idx,
                                } },
                                .body_indices = case.body,
                            } }) catch @panic("out of memory");
                        }
                        if (has_else) {
                            worklist.append(info.arena, .{ .sub = .{
                                .func_index = func_index,
                                .instr_index = idx,
                                .tag = .{ .loop_switch_case = .{
                                    .case_index = @intCast(bodies.cases.len),
                                    .num_cases = num_cases,
                                    .loop_switch_inst = idx,
                                } },
                                .body_indices = bodies.else_body,
                            } }) catch @panic("out of memory");
                        }
                    }
                }

                // Check for nested loop
                if (tag == .loop) {
                    if (extractBlockBody(idx, info.data, info.extra)) |body| {
                        worklist.append(info.arena, .{ .sub = .{
                            .func_index = func_index,
                            .instr_index = idx,
                            .tag = .loop_body,
                            .body_indices = body,
                        } }) catch @panic("out of memory");
                    }
                }

                // Check for union tag safety pattern (cmp_eq in get_union_tag + cmp_eq + cond_br pattern)
                // Noop these to avoid false positives when assigning to undefined unions
                const is_union_tag_safety = tag == .cmp_eq and
                    isUnionTagSafetyPattern(info.ip, idx, info.tags, info.data, info.extra);

                // If this is a block with a body, recursively push the body items to stack.
                // Stack is LIFO: we want output order [15, 16, 17, 18, 19, 22, 23, 24, 31, 32, 33, 34]
                // So main stack should be [34, 33, 32, 31, 24, 23, 22, 19, 18, 17, 16, 15] after pushing.
                //
                // For block 14 with body [15, 16, 17, 18, 19, 32, 33, 34] where 19 has body [22, 23, 24, 31]:
                // Iterate descending: 34, 33, 32, 19, 18, 17, 16, 15
                // When we hit 19: first recursively push 19's body [31, 24, 23, 22], THEN push 19
                //
                // Using explicit stack to simulate recursion:
                // Each frame has: body slice, position, and optional pending_emit (block to emit after body)
                if (tag == .block or tag == .dbg_inline_block) {
                    const Frame = struct {
                        body: []const u32,
                        pos: usize,
                        pending_emit: ?struct { idx: u32, is_dotq: bool } = null,
                    };
                    var call_stack: std.ArrayListUnmanaged(Frame) = .empty;

                    if (block_body_map.get(idx)) |body| {
                        call_stack.append(info.arena, .{ .body = body, .pos = body.len }) catch @panic("out of memory");
                    }

                    while (call_stack.items.len > 0) {
                        const frame = &call_stack.items[call_stack.items.len - 1];

                        // First, emit any pending block from a previous iteration
                        if (frame.pending_emit) |pend| {
                            const pend_tag = info.tags[pend.idx];
                            const pend_datum = info.data[pend.idx];
                            stack.append(info.arena, .{ .idx = pend.idx, .tag = pend_tag, .datum = pend_datum, .is_noop = false, .is_dotq_pattern = pend.is_dotq }) catch @panic("out of memory");
                            frame.pending_emit = null;
                            continue;
                        }

                        if (frame.pos == 0) {
                            // Done with this frame
                            _ = call_stack.pop();
                            continue;
                        }
                        frame.pos -= 1;
                        const body_idx = frame.body[frame.pos];
                        const body_tag = info.tags[body_idx];
                        const body_datum = info.data[body_idx];

                        // Check for worklist entries
                        var body_is_dotq_pattern = false;
                        if (body_tag == .cond_br) {
                            if (isDotQPattern(info.ip, body_idx, info.tags, info.data, info.extra)) {
                                body_is_dotq_pattern = true;
                            } else if (extractCondBrBodies(body_idx, info.data, info.extra)) |bodies| {
                                worklist.append(info.arena, .{ .sub = .{
                                    .func_index = func_index,
                                    .instr_index = body_idx,
                                    .tag = .cond_br_true,
                                    .body_indices = bodies.then,
                                } }) catch @panic("out of memory");
                                worklist.append(info.arena, .{ .sub = .{
                                    .func_index = func_index,
                                    .instr_index = body_idx,
                                    .tag = .cond_br_false,
                                    .body_indices = bodies.@"else",
                                } }) catch @panic("out of memory");
                            }
                        }
                        if (body_tag == .switch_br) {
                            if (extractSwitchBrBodies(info.arena, info.ip, body_idx, info.tags, info.data, info.extra)) |bodies| {
                                const has_else = bodies.else_body.len > 0;
                                const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                                for (bodies.cases, 0..) |case, case_idx| {
                                    const union_tag_body: ?UnionTagCheck = if (bodies.union_operand != null and case.field_index != null and case.field_type != null)
                                        .{ .union_inst = bodies.union_operand.?, .field_index = case.field_index.?, .field_type = case.field_type.? }
                                    else
                                        null;
                                    worklist.append(info.arena, .{ .sub = .{
                                        .func_index = func_index,
                                        .instr_index = body_idx,
                                        .tag = .{ .switch_case = .{
                                            .case_index = @intCast(case_idx),
                                            .num_cases = num_cases,
                                            .union_tag = union_tag_body,
                                        } },
                                        .body_indices = case.body,
                                    } }) catch @panic("out of memory");
                                }
                                if (has_else) {
                                    worklist.append(info.arena, .{ .sub = .{
                                        .func_index = func_index,
                                        .instr_index = body_idx,
                                        .tag = .{ .switch_case = .{
                                            .case_index = @intCast(bodies.cases.len),
                                            .num_cases = num_cases,
                                            .union_tag = null,
                                        } },
                                        .body_indices = bodies.else_body,
                                    } }) catch @panic("out of memory");
                                }
                            }
                        }
                        if (body_tag == .loop) {
                            if (extractBlockBody(body_idx, info.data, info.extra)) |loop_body| {
                                worklist.append(info.arena, .{ .sub = .{
                                    .func_index = func_index,
                                    .instr_index = body_idx,
                                    .tag = .loop_body,
                                    .body_indices = loop_body,
                                } }) catch @panic("out of memory");
                            }
                        }

                        // If nested block (including dbg_inline_block), defer emit and push new frame for its body
                        if (body_tag == .block or body_tag == .dbg_inline_block) {
                            if (block_body_map.get(body_idx)) |nested_body| {
                                frame.pending_emit = .{ .idx = body_idx, .is_dotq = body_is_dotq_pattern };
                                call_stack.append(info.arena, .{ .body = nested_body, .pos = nested_body.len }) catch @panic("out of memory");
                                continue;
                            }
                        }

                        // Push this item to main stack
                        stack.append(info.arena, .{ .idx = body_idx, .tag = body_tag, .datum = body_datum, .is_noop = false, .is_dotq_pattern = body_is_dotq_pattern }) catch @panic("out of memory");
                    }
                }

                stack.append(info.arena, .{ .idx = idx, .tag = tag, .datum = datum, .is_noop = is_union_tag_safety, .is_dotq_pattern = is_dotq_pattern }) catch @panic("out of memory");
            }
        },
    }

    // Pop from stack to generate lines in forward order
    var lines: std.ArrayListUnmanaged([]const u8) = .empty;
    var total_len: usize = 0;
    var arg_counter: u32 = 0;

    // For sub functions, inject tag line at the start for refinement
    switch (item) {
        .sub => |s| switch (s.tag) {
            .cond_br_true, .cond_br_false => {
                // Get the condition operand from the cond_br instruction
                const cond_br_datum = info.data[s.instr_index];
                const condition_ref = cond_br_datum.pl_op.operand;
                const condition_idx: ?usize = if (condition_ref.toIndex()) |idx| @intFromEnum(idx) else null;
                const is_true_branch = s.tag == .cond_br_true;

                // Check if this is a union tag comparison pattern
                const union_tag: ?UnionTagCheck = if (condition_idx) |cond_idx|
                    getUnionTagCheck(info.arena, info.ip, cond_idx, info.tags, info.data)
                else
                    null;

                const cond_br_line = generateCondBrTagLine(info.arena, is_true_branch, condition_idx, union_tag, emptySlice(info, condition_ref, is_true_branch), checkedResult(info, condition_ref, is_true_branch));
                lines.append(info.arena, cond_br_line) catch @panic("out of memory");
                total_len += cond_br_line.len;
            },
            .switch_case => |sc| {
                // Inject SwitchBr tag at the start of switch case
                const switch_br_line = generateSwitchBrTagLine(info.arena, sc.case_index, sc.num_cases, sc.union_tag);
                lines.append(info.arena, switch_br_line) catch @panic("out of memory");
                total_len += switch_br_line.len;
            },
            .loop_switch_case => |lsc| {
                // Inject LoopSwitchBr tag at the start of loop switch case
                const loop_switch_br_line = generateLoopSwitchBrTagLine(info.arena, lsc.case_index, lsc.num_cases, lsc.loop_switch_inst);
                lines.append(info.arena, loop_switch_br_line) catch @panic("out of memory");
                total_len += loop_switch_br_line.len;
            },
            .loop_body => {
                // No special tag line needed for loop body - loop handling is done in Inst.loop()
            },
            .remap_true, .remap_false => {
                // No tag injection needed - remap_br handles setup via splatRemapSetup
            },
        },
        .full => {},
    }

    // Find what is skipped after null checks and calls. A labeled block goes around the code whose rest can be.
    const null_checks: NullChecks = .init(info, switch (item) {
        .full => info.extra[info.extra[0] + 1 ..][0..info.extra[info.extra[0]]],
        .sub => |s| s.body_indices,
    });
    var skips: std.AutoHashMapUnmanaged(u32, Skip) = .empty; // by cond_br or call
    var branch_skips: std.AutoHashMapUnmanaged(u32, BranchSkips) = .empty; // by cond_br or switch_br
    var known_skips: std.AutoHashMapUnmanaged(u32, KnownSkips) = .empty; // same
    var labels: std.AutoHashMapUnmanaged(u32, void) = .empty; // blocks to skip the rest of
    var label_function = false;
    for (stack.items) |instr| {
        if (instr.is_noop or instr.is_dotq_pattern or instr.remap_call_idx != null) continue;
        if (null_checks.skipAfterKnown(instr.idx)) |known| {
            known_skips.put(info.arena, instr.idx, known) catch @panic("out of memory");
            for (0..known.after.len + 1) |i| switch (if (i == 0) known.left else known.after[i - 1]) {
                .nothing => {},
                .rest_of_block => |block| labels.put(info.arena, block, {}) catch @panic("out of memory"),
                .rest_of_function => if (item == .full) {
                    label_function = true;
                },
            };
        }
        const targets: [2]?Skip = if (null_checks.skipAfterBranches(instr.idx)) |ending| targets: {
            branch_skips.put(info.arena, instr.idx, ending) catch @panic("out of memory");
            break :targets .{ ending.left, ending.jumped };
        } else targets: {
            const skip = switch (instr.tag) {
                .cond_br => null_checks.skipAfter(instr.idx),
                .call, .call_always_tail, .call_never_tail, .call_never_inline => null_checks.skipAfterCall(instr.idx),
                else => null,
            } orelse continue; // nothing to skip
            skips.put(info.arena, instr.idx, skip) catch @panic("out of memory");
            break :targets .{ skip, null };
        };
        for (targets) |target| switch (target orelse continue) { // doesn't end like this
            .nothing => {},
            .rest_of_block => |block| labels.put(info.arena, block, {}) catch @panic("out of memory"),
            .rest_of_function => if (item == .full) {
                label_function = true;
            },
        };
    }
    var closes: std.AutoHashMapUnmanaged(u32, []const u8) = .empty; // what follows an open block
    var it = info.open_blocks.keyIterator();
    while (it.next()) |block| {
        if (!null_checks.all.contains(block.*)) continue; // in another generated function
        const is_inlined = null_checks.parents.contains(block.*) or std.mem.indexOfScalar(u32, null_checks.body, block.*) != null;
        if (!is_inlined) continue; // same
        var skipped: NullChecks.Set = .empty;
        const skip = null_checks.skipRest(block.*, &skipped, &.{});
        switch (skip) {
            .nothing => {},
            .rest_of_block => |outer| labels.put(info.arena, outer, {}) catch @panic("out of memory"),
            .rest_of_function => if (item == .full) {
                label_function = true;
            },
        }
        const close = clr_allocator.allocPrint(info.arena, "    if (!try Inst.close_block(state, {d})) {s};\n", .{ block.*, skipStatement(info.arena, skip, ".left", item.isSub()) }, null);
        closes.put(info.arena, block.*, close) catch @panic("out of memory");
    }
    var open_labels: std.ArrayListUnmanaged(u32) = .empty;
    if (label_function) {
        const line = "    end: {\n";
        lines.append(info.arena, line) catch @panic("out of memory");
        total_len += line.len;
    }

    while (stack.items.len > 0) {
        const instr = stack.pop().?;
        // Instructions outside of the body can be anywhere
        if (body_set.contains(instr.idx)) while (open_labels.items.len > 0) {
            const label = open_labels.items[open_labels.items.len - 1];
            var block = null_checks.parents.get(instr.idx);
            while (block != null and block.? != label) block = null_checks.parents.get(block.?);
            if (block != null) break; // still in it
            _ = open_labels.pop();
            const end = "    }\n";
            lines.append(info.arena, end) catch @panic("out of memory");
            total_len += end.len;
            const close = closes.get(label) orelse continue; // no jump leaves it early
            lines.append(info.arena, close) catch @panic("out of memory");
            total_len += close.len;
        };
        var line: []const u8 = undefined;
        if (info.merged_slices) |merged| merged.clearRetainingCapacity();

        if (instr.is_noop) {
            // Generate noop for unreferenced instruction
            line = generateNoopLine(info.arena, instr.idx);
        } else if (instr.tag == .cond_br) {
            if (instr.remap_call_idx) |call_idx| {
                // Remap pattern: generate fused remap_br instruction
                line = generateRemapBrLine(info, instr.idx, call_idx, func_index);
            } else if (instr.is_dotq_pattern) {
                // DotQ pattern: generate Inst.apply with cond_br tag for narrowing,
                // but don't reference branch functions (they're not generated)
                const cond_br_datum = info.data[instr.idx];
                const condition_ref = cond_br_datum.pl_op.operand;
                const condition_idx: ?u32 = if (condition_ref.toIndex()) |i| @intFromEnum(i) else null;
                line = generateDotQCondBrLine(info.arena, instr.idx, condition_idx);
            } else {
                // Generate Inst.cond_br call with function references
                line = if (branch_skips.get(instr.idx)) |ending|
                    generateEndingBrLine(info.arena, endingCondBrCall(info, instr.idx, func_index, ending.ends), ending, item.isSub())
                else if (skips.get(instr.idx)) |skip|
                    generateNullCheckBrLine(info.arena, instr.idx, func_index, skip, item.isSub())
                else
                    generateCondBrLine(info, instr.idx, func_index);
            }
        } else if (instr.tag == .switch_br) {
            // Generate Inst.switch_br call with all case function references
            if (extractSwitchBrBodies(info.arena, info.ip, instr.idx, info.tags, info.data, info.extra)) |bodies| {
                const has_else = bodies.else_body.len > 0;
                const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                line = if (branch_skips.get(instr.idx)) |ending|
                    generateEndingBrLine(info.arena, endingSwitchBrCall(info.arena, instr.idx, func_index, ending.ends), ending, item.isSub())
                else
                    generateSwitchBrLine(info.arena, instr.idx, func_index, num_cases);
            } else {
                // Fallback to noop if extraction fails
                line = generateNoopLine(info.arena, instr.idx);
            }
        } else if (instr.tag == .loop_switch_br) {
            // Generate Inst.loop_switch_br call with all case function references
            if (extractSwitchBrBodies(info.arena, info.ip, instr.idx, info.tags, info.data, info.extra)) |bodies| {
                const has_else = bodies.else_body.len > 0;
                const num_cases: u32 = @intCast(bodies.cases.len + @as(usize, if (has_else) 1 else 0));
                line = generateLoopSwitchBrLine(info.arena, instr.idx, func_index, num_cases);
            } else {
                // Fallback to noop if extraction fails
                line = generateNoopLine(info.arena, instr.idx);
            }
        } else if (instr.tag == .loop) {
            // Generate Inst.loop call with body function reference
            line = generateLoopLine(info, instr.idx, func_index);
        } else {
            line = _instLine(info, instr.tag, instr.datum, instr.idx, &arg_counter);
            // The only other instructions with something to skip are calls
            if (skips.get(instr.idx)) |skip| {
                const check = generateCallEndLine(info.arena, instr.idx, skip, item.isSub());
                line = clr_allocator.allocPrint(info.arena, "{s}{s}", .{ line, check }, line.len + check.len + 1);
            }
        }

        if (known_skips.get(instr.idx)) |known| line = generateKnownBrLine(info, instr.tag, instr.idx, func_index, known, item.isSub(), line);

        if (info.merged_slices) |merged| for (merged.items) |ip_idx| {
            line = clr_allocator.allocPrint(info.arena, "    Inst.mergeGlobalElements(state, {d});\n{s}", .{ ip_idx, line }, line.len + 64);
        };

        lines.append(info.arena, line) catch @panic("out of memory");
        total_len += line.len;

        const is_open = closes.contains(instr.idx);
        if (labels.contains(instr.idx) or is_open) {
            open_labels.append(info.arena, instr.idx) catch @panic("out of memory");
            const open = if (is_open) clr_allocator.allocPrint(info.arena, "    try Inst.open_block(state, {d});\n", .{instr.idx}, null) else "";
            const label = if (labels.contains(instr.idx)) clr_allocator.allocPrint(info.arena, "end_{d}: ", .{instr.idx}, null) else "";
            const start = clr_allocator.allocPrint(info.arena, "{s}    {s}{{\n", .{ open, label }, null);
            lines.append(info.arena, start) catch @panic("out of memory");
            total_len += start.len;
        }
    }
    while (open_labels.pop()) |label| {
        const end = clr_allocator.allocPrint(info.arena, "    }}\n{s}", .{closes.get(label) orelse ""}, null);
        lines.append(info.arena, end) catch @panic("out of memory");
        total_len += end.len;
    }
    if (label_function) {
        const end = "    }\n";
        lines.append(info.arena, end) catch @panic("out of memory");
        total_len += end.len;
    }

    // Concatenate all lines
    const body_lines = info.arena.alloc(u8, total_len) catch @panic("out of memory");
    var pos: usize = 0;
    for (lines.items) |line| {
        @memcpy(body_lines[pos..][0..line.len], line);
        pos += line.len;
    }

    // For sub functions, check if body contains ret_safe - if so, don't discard caller params
    const discard_caller_params = switch (item) {
        .full => false, // doesn't matter for full functions
        .sub => |s| blk: {
            for (s.body_indices) |body_idx| {
                if (info.tags[body_idx] == .ret_safe) break :blk false;
            }
            break :blk true;
        },
    };

    // Generate complete function with header/footer
    const header_str = item.header(info.arena, params, fqn, file_path, base_line, info.tags.len, discard_caller_params);
    const footer_str = item.footer(info.arena, _canEndProgram(info.tags));

    const func_len = header_str.len + body_lines.len + footer_str.len;
    const func_buf = info.arena.alloc(u8, func_len) catch @panic("out of memory");
    pos = 0;
    @memcpy(func_buf[pos..][0..header_str.len], header_str);
    pos += header_str.len;
    @memcpy(func_buf[pos..][0..body_lines.len], body_lines);
    pos += body_lines.len;
    @memcpy(func_buf[pos..][0..footer_str.len], footer_str);

    return func_buf;
}

/// Generate a null check that skips the code after it if the optional is known to be null.
fn generateNullCheckBrLine(arena: std.mem.Allocator, cond_br_idx: u32, func_index: u32, skip: Skip, is_sub: bool) []const u8 {
    const call = clr_allocator.allocPrint(arena, "try Inst.null_check_br(state, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d})", .{ cond_br_idx, func_index, cond_br_idx, func_index, cond_br_idx }, null);
    return switch (skip) {
        .nothing => clr_allocator.allocPrint(arena, "    _ = {s};\n", .{call}, null),
        .rest_of_block => |block| clr_allocator.allocPrint(arena, "    if ({s} != null) break :end_{d};\n", .{ call, block }, null),
        .rest_of_function => |rest| if (!is_sub)
            clr_allocator.allocPrint(arena, "    if ({s} != null) break :end;\n", .{call}, null)
        else if (rest.jumped_before)
            clr_allocator.allocPrint(arena, "    if ({s} != null) return;\n", .{call}, null)
        else
            clr_allocator.allocPrint(arena, "    if ({s}) |end| return Inst.endPath(state, end);\n", .{call}, null),
    };
}

/// Generate branches of which only one runs if the condition is known. `unknown` is the code for when it isn't.
fn generateKnownBrLine(info: *const FnInfo, tag: Tag, inst: u32, func_index: u32, skips: KnownSkips, is_sub: bool, unknown: []const u8) []const u8 {
    const arena = info.arena;
    const condition: u32 = @intFromEnum(info.data[inst].pl_op.operand.toIndex().?); // skipAfterKnown checks it
    const left = skipStatement(arena, skips.left, ".left", is_sub);
    if (tag == .cond_br) {
        const after_true = skipStatement(arena, skips.after[0], ".jumped", is_sub);
        const after_false = skipStatement(arena, skips.after[1], ".jumped", is_sub);
        return clr_allocator.allocPrint(arena,
            \\    if (Inst.known_condition(state, {d})) |is_true| switch (try Inst.known_cond_br(state, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d}, is_true, .{{ .{s}, .{s} }})) {{
            \\        .left => {s},
            \\        .jumped => if (is_true) {s} else {s},
            \\    }} else {{
            \\    {s}    }}
            \\
        , .{ condition, inst, func_index, inst, func_index, inst, @tagName(skips.ends[0]), @tagName(skips.ends[1]), left, after_true, after_false, unknown }, unknown.len + 1024);
    }

    const bodies = extractSwitchBrBodies(arena, info.ip, inst, info.tags, info.data, info.extra).?; // same
    var functions: []const u8 = "";
    var after: []const u8 = "";
    var ends: []const u8 = "";
    for (skips.after, skips.ends, 0..) |skip, end, i| {
        ends = clr_allocator.allocPrint(arena, "{s} .{s},", .{ ends, @tagName(end) }, ends.len + 32);
        functions = clr_allocator.allocPrint(arena, "{s} fn_{d}_switch_case_{d}_{d},", .{ functions, func_index, i, inst }, functions.len + 128);
        after = clr_allocator.allocPrint(arena, "{s} {d} => {s},", .{ after, i, skipStatement(arena, skip, ".jumped", is_sub) }, after.len + 128);
    }
    const cases = knownCasesString(info, bodies).?; // same
    return clr_allocator.allocPrint(arena,
        \\    if (Inst.known_case(state, {d}, {s})) |case| switch (try Inst.known_switch_br(state, {d}, .{{{s} }}, case, .{{{s} }})) {{
        \\        .left => {s},
        \\        .jumped => switch (case) {{{s} else => unreachable }},
        \\    }} else {{
        \\    {s}    }}
        \\
    , .{ condition, cases, inst, functions, ends, left, after, unknown }, ends.len + cases.len + functions.len + after.len + unknown.len + 1024);
}

/// Generate branches that skip the code after them if they ended.
fn generateEndingBrLine(arena: std.mem.Allocator, call: []const u8, skips: BranchSkips, is_sub: bool) []const u8 {
    const jumped = skips.jumped orelse return clr_allocator.allocPrint(arena, "    if (try {s} != null) {s};\n", .{ call, skipStatement(arena, skips.left.?, ".left", is_sub) }, call.len + 256);
    const left = skips.left orelse return clr_allocator.allocPrint(arena, "    if (try {s} != null) {s};\n", .{ call, skipStatement(arena, jumped, ".jumped", is_sub) }, call.len + 256);
    return clr_allocator.allocPrint(arena,
        \\    if (try {s}) |end| switch (end) {{
        \\        .left => {s},
        \\        .jumped => {s},
        \\    }};
        \\
    , .{ call, skipStatement(arena, left, ".left", is_sub), skipStatement(arena, jumped, ".jumped", is_sub) }, call.len + 512);
}

fn skipStatement(arena: std.mem.Allocator, skip: Skip, end: []const u8, is_sub: bool) []const u8 {
    return switch (skip) {
        .nothing => "{}",
        .rest_of_block => |block| clr_allocator.allocPrint(arena, "break :end_{d}", .{block}, null),
        .rest_of_function => |rest| if (!is_sub)
            "break :end"
        else if (rest.jumped_before)
            "return"
        else
            clr_allocator.allocPrint(arena, "return Inst.endPath(state, {s})", .{end}, null),
    };
}

fn endingCondBrCall(info: *const FnInfo, inst: u32, func_index: u32, ends: []const BranchEnd) []const u8 {
    const condition = info.data[inst].pl_op.operand.toIndex();
    const is_null_check = if (condition) |idx| switch (info.tags[@intFromEnum(idx)]) {
        .is_non_null, .is_null, .is_non_err => true,
        else => false,
    } else false;
    return clr_allocator.allocPrint(info.arena, "Inst.{s}(state, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d}, .{{ .{s}, .{s} }})", .{
        if (is_null_check) "ending_null_check_br" else "ending_cond_br", inst, func_index, inst, func_index, inst, @tagName(ends[0]), @tagName(ends[1]),
    }, null);
}

fn endingSwitchBrCall(arena: std.mem.Allocator, inst: u32, func_index: u32, ends: []const BranchEnd) []const u8 {
    var functions: []const u8 = "";
    var names: []const u8 = "";
    for (ends, 0..) |end, i| {
        functions = clr_allocator.allocPrint(arena, "{s} fn_{d}_switch_case_{d}_{d},", .{ functions, func_index, i, inst }, functions.len + 128);
        names = clr_allocator.allocPrint(arena, "{s} .{s},", .{ names, @tagName(end) }, names.len + 32);
    }
    return clr_allocator.allocPrint(arena, "Inst.ending_switch_br(state, {d}, .{{{s} }}, .{{{s} }})", .{ inst, functions, names }, functions.len + names.len + 128);
}

/// Generate the check after a call that skips the code after it if the function didn't return.
fn generateCallEndLine(arena: std.mem.Allocator, call_idx: u32, skip: Skip, is_sub: bool) []const u8 {
    return switch (skip) {
        .nothing => unreachable, // something always follows a call
        .rest_of_block => |block| clr_allocator.allocPrint(arena, "    if (Inst.skipsUnreturned(state, {d})) break :end_{d};\n", .{ call_idx, block }, null),
        .rest_of_function => |rest| if (!is_sub)
            clr_allocator.allocPrint(arena, "    if (Inst.neverReturned(state, {d})) break :end;\n", .{call_idx}, null)
        else if (rest.jumped_before)
            clr_allocator.allocPrint(arena, "    if (Inst.skipsUnreturned(state, {d})) return;\n", .{call_idx}, null)
        else
            clr_allocator.allocPrint(arena, "    if (Inst.neverReturned(state, {d})) return Inst.endPath(state, .left);\n", .{call_idx}, null),
    };
}

/// Generate the Inst.cond_br call line with new naming scheme
fn generateCondBrLine(info: *const FnInfo, cond_br_idx: u32, func_index: u32) []const u8 {
    const arena = info.arena;
    if (info.counted.byCondBr(cond_br_idx)) |counted| {
        const name, const runs = switch (counted.runs) {
            .constant => |n| .{ "counted_cond_br", if (isLong(counted)) sample_len else n },
            .slice => |inst| .{ "slice_cond_br", inst },
        };
        return clr_allocator.allocPrint(arena,
            \\    try Inst.{s}(state, {d}, {d}, {d}, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d});
            \\
        , .{ name, cond_br_idx, counted.loop, counted.block, runs, func_index, cond_br_idx, func_index, cond_br_idx }, null);
    }
    return clr_allocator.allocPrint(arena,
        \\    try Inst.cond_br(state, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d});
        \\
    , .{ cond_br_idx, func_index, cond_br_idx, func_index, cond_br_idx }, null);
}

/// Generate fused remap_br instruction line.
/// This combines call(remap) + is_non_null + cond_br into a single instruction
/// that handles both branches with proper memory semantics via splatRemapSetup.
fn generateRemapBrLine(info: *const FnInfo, cond_br_idx: u32, call_idx: u32, func_index: u32) []const u8 {
    // Extract call arguments from the remap call instruction
    const call_datum = info.data[call_idx];
    const payload_index = call_datum.pl_op.payload;

    // Call payload structure: args_len, then args_len Ref values
    const args_len = info.extra[payload_index];

    // remap args: (allocator, old_slice, new_size) - we only need old_slice
    var old_slice_src: []const u8 = ".{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } }";
    if (args_len >= 2) {
        const old_slice_ref: Ref = @enumFromInt(info.extra[payload_index + 2]);
        old_slice_src = srcString(info, old_slice_ref);
    }

    // Get return type from call instruction using payloadCallParts
    const call_parts = payloadCallParts(info, call_datum);
    const return_type_str = call_parts.return_type;

    return clr_allocator.allocPrint(info.arena,
        \\    try Inst.remap_br(state, {d}, fn_{d}_cond_br_true_{d}, fn_{d}_cond_br_false_{d}, .{{ .old_slice = {s}, .return_type = {s}, .call_idx = {d} }});
        \\
    , .{ cond_br_idx, func_index, cond_br_idx, func_index, cond_br_idx, old_slice_src, return_type_str, call_idx }, null);
}

/// Generate Inst.apply with cond_br tag for dotQ patterns (.? operator)
/// This narrows null_safety state without generating branch functions
/// The true branch is always taken (after the safety check, the optional is non-null)
fn generateDotQCondBrLine(arena: std.mem.Allocator, cond_br_idx: u32, condition_idx: ?u32) []const u8 {
    if (condition_idx) |cond_idx| {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, {d}, .{{ .cond_br = .{{ .branch = true, .condition_idx = {d} }} }});
            \\
        , .{ cond_br_idx, cond_idx }, null);
    } else {
        // No condition index - use null
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, {d}, .{{ .cond_br = .{{ .branch = true, .condition_idx = null }} }});
            \\
        , .{cond_br_idx}, null);
    }
}

/// Generate the Inst.loop call line with body function reference
fn generateLoopLine(info: *const FnInfo, loop_idx: u32, func_index: u32) []const u8 {
    const line = generateLoopCall(info, loop_idx, func_index);
    const counted = info.counted.byLoop(loop_idx) orelse return line;
    const same_length = sweptConstants(info, loop_idx, .same_length);
    const others = sweptConstants(info, loop_idx, .others);
    if (same_length.len == 0 and others.len == 0) return line;
    // What the loop indexes can be a global, whose elements may not be told apart
    return clr_allocator.allocPrint(info.arena,
        \\    if (Inst.globalsFitLoop(state, &.{{ {s} }}, &.{{ {s} }}, {})) {{
        \\{s}    }} else {{
        \\    try Inst.loop(state, {d}, fn_{d}_loop_body_{d});
        \\    }}
        \\
    , .{ same_length, others, isLong(counted) or counted.runs == .slice, line, loop_idx, func_index, loop_idx }, null);
}

fn generateLoopCall(info: *const FnInfo, loop_idx: u32, func_index: u32) []const u8 {
    const arena = info.arena;
    if (info.counted.byLoop(loop_idx)) |counted| {
        switch (counted.runs) {
            .constant => |runs| return if (isLong(counted)) clr_allocator.allocPrint(arena,
                \\    try Inst.sampled_loop(state, {d}, &.{{ {s} }}, &.{{ {s} }}, fn_{d}_loop_body_{d});
                \\
            , .{ loop_idx, sweptBases(info, loop_idx, .same_length), sweptBases(info, loop_idx, .others), func_index, loop_idx }, null) else clr_allocator.allocPrint(arena,
                \\    try Inst.counted_loop(state, {d}, {d}, &.{{ {s} }}, fn_{d}_loop_body_{d});
                \\
            , .{ loop_idx, runs, sweptBases(info, loop_idx, .all), func_index, loop_idx }, null),
            .slice => |slice| return clr_allocator.allocPrint(arena,
                \\    try Inst.slice_loop(state, {d}, {d}, &.{{ {s} }}, &.{{ {s} }}, fn_{d}_loop_body_{d});
                \\
            , .{ loop_idx, slice, sweptBases(info, loop_idx, .same_length), sweptBases(info, loop_idx, .others), func_index, loop_idx }, null),
        }
    }
    for (info.counted.filling) |counted| if (counted.loop == loop_idx) return clr_allocator.allocPrint(arena,
        \\    try Inst.filling_loop(state, {d}, {d}, &.{{ {s} }}, fn_{d}_loop_body_{d});
        \\
    , .{ loop_idx, FillingLoops.exitOf(info, counted).?, counted.args, func_index, loop_idx }, null); // checked by `find`
    return clr_allocator.allocPrint(arena,
        \\    try Inst.loop(state, {d}, fn_{d}_loop_body_{d});
        \\
    , .{ loop_idx, func_index, loop_idx }, null);
}

/// Generate noop line for unreferenced instructions (gaps in the AIR array)
fn generateNoopLine(arena: std.mem.Allocator, idx: u32) []const u8 {
    return clr_allocator.allocPrint(arena,
        \\    try Inst.apply(state, {d}, .{{ .noop = .{{}} }});
        \\
    , .{idx}, null);
}

/// Generate CondBr tag line at the start of branch functions for null_safety refinement
fn generateCondBrTagLine(arena: std.mem.Allocator, is_true_branch: bool, condition_idx: ?usize, union_tag: ?UnionTagCheck, empty_slice: ?u32, checked_result: ?CheckedResult) []const u8 {
    // Only emit union_tag if it's set (defaults to null in tag.zig)
    if (union_tag) |ut| {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .cond_br = .{{ .branch = {}, .condition_idx = {?d}, .union_tag = .{{ .union_inst = {d}, .field_index = {d}, .field_type = {s} }} }} }});
            \\
        , .{ is_true_branch, condition_idx, ut.union_inst, ut.field_index, ut.field_type }, null);
    } else if (empty_slice) |slice| {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .cond_br = .{{ .branch = {}, .condition_idx = {?d}, .empty_slice = {d} }} }});
            \\
        , .{ is_true_branch, condition_idx, slice }, null);
    } else if (checked_result) |call| {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .cond_br = .{{ .branch = {}, .condition_idx = {?d}, .checked_result = .{{ .inst = {d}, .returned = {} }} }} }});
            \\
        , .{ is_true_branch, condition_idx, call.inst, call.returned }, null);
    } else {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .cond_br = .{{ .branch = {}, .condition_idx = {?d} }} }});
            \\
        , .{ is_true_branch, condition_idx }, null);
    }
}

/// Generate Inst.switch_br call with all case function references.
/// The function builds a tuple of function pointers for all cases.
fn generateSwitchBrLine(arena: std.mem.Allocator, switch_idx: u32, func_index: u32, num_cases: u32) []const u8 {
    // Build the tuple of function pointers: .{ fn_X_switch_case_0_Y, fn_X_switch_case_1_Y, ... }
    var case_fns: []const u8 = ".{";
    for (0..num_cases) |i| {
        if (i > 0) {
            case_fns = clr_allocator.allocPrint(arena, "{s}, fn_{d}_switch_case_{d}_{d}", .{
                case_fns,
                func_index,
                i,
                switch_idx,
            }, null);
        } else {
            case_fns = clr_allocator.allocPrint(arena, "{s} fn_{d}_switch_case_{d}_{d}", .{
                case_fns,
                func_index,
                i,
                switch_idx,
            }, null);
        }
    }
    case_fns = clr_allocator.allocPrint(arena, "{s} }}", .{case_fns}, null);

    return clr_allocator.allocPrint(arena,
        \\    try Inst.switch_br(state, {d}, {s});
        \\
    , .{ switch_idx, case_fns }, null);
}

/// Generate SwitchBr tag line at the start of switch case functions
fn generateSwitchBrTagLine(arena: std.mem.Allocator, case_index: u32, num_cases: u32, union_tag: ?UnionTagCheck) []const u8 {
    if (union_tag) |ut| {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .switch_br = .{{ .case_index = {d}, .num_cases = {d}, .union_tag = .{{ .union_inst = {d}, .field_index = {d}, .field_type = {s} }} }} }});
            \\
        , .{ case_index, num_cases, ut.union_inst, ut.field_index, ut.field_type }, null);
    } else {
        return clr_allocator.allocPrint(arena,
            \\    try Inst.apply(state, 0, .{{ .switch_br = .{{ .case_index = {d}, .num_cases = {d} }} }});
            \\
        , .{ case_index, num_cases }, null);
    }
}

/// Generate Inst.loop_switch_br call with all case function references.
/// Similar to generateSwitchBrLine but for loop_switch_br (labeled switch with continue).
fn generateLoopSwitchBrLine(arena: std.mem.Allocator, switch_idx: u32, func_index: u32, num_cases: u32) []const u8 {
    // Build the tuple of function pointers: .{ fn_X_loop_switch_case_0_Y, fn_X_loop_switch_case_1_Y, ... }
    var case_fns: []const u8 = ".{";
    for (0..num_cases) |i| {
        if (i > 0) {
            case_fns = clr_allocator.allocPrint(arena, "{s}, fn_{d}_loop_switch_case_{d}_{d}", .{
                case_fns,
                func_index,
                i,
                switch_idx,
            }, null);
        } else {
            case_fns = clr_allocator.allocPrint(arena, "{s} fn_{d}_loop_switch_case_{d}_{d}", .{
                case_fns,
                func_index,
                i,
                switch_idx,
            }, null);
        }
    }
    case_fns = clr_allocator.allocPrint(arena, "{s} }}", .{case_fns}, null);

    return clr_allocator.allocPrint(arena,
        \\    try Inst.loop_switch_br(state, {d}, {s});
        \\
    , .{ switch_idx, case_fns }, null);
}

/// Generate LoopSwitchBr tag line at the start of loop switch case functions
fn generateLoopSwitchBrTagLine(arena: std.mem.Allocator, case_index: u32, num_cases: u32, loop_switch_inst: u32) []const u8 {
    return clr_allocator.allocPrint(arena,
        \\    try Inst.apply(state, 0, .{{ .loop_switch_br = .{{ .case_index = {d}, .num_cases = {d}, .loop_switch_inst = {d} }} }});
        \\
    , .{ case_index, num_cases, loop_switch_inst }, null);
}

/// Generate the getName function that maps field IDs to field names.
pub fn emitGetName(name_map: *std.AutoHashMapUnmanaged(u32, []const u8)) []const u8 {
    const allocator = clr_allocator.allocator();

    // Build switch arms
    var arms: std.ArrayListUnmanaged(u8) = .empty;

    var it = name_map.iterator();
    while (it.next()) |entry| {
        const id = entry.key_ptr.*;
        const name = entry.value_ptr.*;
        const arm = clr_allocator.allocPrint(allocator, "        {d} => \"{s}\",\n", .{ id, name }, null);
        arms.appendSlice(allocator, arm) catch @panic("OOM");
    }

    // Build final function
    // Size hint: arms length + function boilerplate (~100 bytes)
    const size_hint = arms.items.len + 200;
    return clr_allocator.allocPrint(allocator,
        \\pub fn getName(id: u32) []const u8 {{
        \\    return switch (id) {{
        \\{s}        else => "unknown",
        \\    }};
        \\}}
        \\
    , .{arms.items}, size_hint);
}

/// Field entry for grouping in emitGetFieldId
const FieldEntry = struct { field_index: u32, name_id: u32 };

/// Generate getFieldId function from combined field mappings.
/// Uses array lookup for field_index within each type_id.
pub fn emitGetFieldId(field_map: *clr.FieldHashMap) []const u8 {
    const allocator = clr_allocator.allocator();

    if (field_map.count() == 0) {
        return 
        \\pub fn getFieldId(type_id: u32, field_index: u32) ?u32 {
        \\    _ = type_id;
        \\    _ = field_index;
        \\    return null;
        \\}
        \\
        ;
    }

    // Group mappings by type_id, tracking max field_index for each type
    var type_groups = std.AutoHashMapUnmanaged(u32, std.ArrayListUnmanaged(FieldEntry)){};

    var it = field_map.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const name_id = entry.value_ptr.*;

        const gop = type_groups.getOrPut(allocator, key.type_id) catch @panic("OOM");
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        gop.value_ptr.append(allocator, .{ .field_index = key.field_index, .name_id = name_id }) catch @panic("OOM");
    }

    // Build switch arms (one per type_id with array of field name IDs)
    var switch_arms: std.ArrayListUnmanaged(u8) = .empty;

    var type_it = type_groups.iterator();
    while (type_it.next()) |type_entry| {
        const type_id = type_entry.key_ptr.*;
        const fields = type_entry.value_ptr.*;

        // Find max field index to size the array
        var max_index: u32 = 0;
        for (fields.items) |field| {
            if (field.field_index > max_index) max_index = field.field_index;
        }

        // Build array with name_ids at their field_index positions
        var array_elems: std.ArrayListUnmanaged(u8) = .empty;
        var i: u32 = 0;
        while (i <= max_index) : (i += 1) {
            if (i > 0) {
                array_elems.appendSlice(allocator, ", ") catch @panic("OOM");
            }
            // Find the name_id for this field_index
            var found: u32 = 0;
            for (fields.items) |field| {
                if (field.field_index == i) {
                    found = field.name_id;
                    break;
                }
            }
            const elem = clr_allocator.allocPrint(allocator, "{d}", .{found}, null);
            array_elems.appendSlice(allocator, elem) catch @panic("OOM");
        }

        const arm = clr_allocator.allocPrint(allocator,
            \\        {d} => &.{{ {s} }},
            \\
        , .{ type_id, array_elems.items }, null);
        switch_arms.appendSlice(allocator, arm) catch @panic("OOM");
    }

    // Build final function with array lookup
    return clr_allocator.allocPrint(allocator,
        \\pub fn getFieldId(type_id: u32, field_index: u32) ?u32 {{
        \\    const fields: []const u32 = switch (type_id) {{
        \\{s}        else => return null,
        \\    }};
        \\    return fields[field_index];
        \\}}
        \\
    , .{switch_arms.items}, null);
}

/// Format: &.{ .{ .field = 1 }, .{ .element = 3 } }
fn formatPath(path: []const clr.PartStep) []const u8 {
    const allocator = clr_allocator.allocator();
    var steps: []const u8 = "";
    for (path) |step| {
        const separator = if (steps.len == 0) "" else ", ";
        steps = switch (step) {
            inline else => |i| clr_allocator.allocPrint(allocator, "{s}{s}.{{ .{s} = {d} }}", .{ steps, separator, @tagName(step), i }, null),
        };
    }
    return clr_allocator.allocPrint(allocator, "&.{{ {s} }}", .{steps}, null);
}

fn formatLocation(loc: clr.SourceLoc) []const u8 {
    return clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .file = \"{s}\", .line = {d}, .column = {d} }}", .{ loc.file, loc.line, loc.column }, null);
}

fn formatGlobalParts(
    parts: []const clr.LinkedPart,
    optionals: []const clr.LinkedOptionals,
    targets: []const clr.LinkedTarget,
    nested: []const clr.LinkedNested,
) []const u8 {
    const allocator = clr_allocator.allocator();
    var result: std.ArrayListUnmanaged(u8) = .empty;
    for (parts) |linked| {
        const path = formatPath(linked.part.path);
        const line = if (linked.part.slice) |slice| blk: {
            const len = if (slice.len) |len| clr_allocator.allocPrint(allocator, "{d}", .{len}, null) else "null";
            break :blk clr_allocator.allocPrint(allocator, "    refinements.addGlobalSlice({d}, {d}, {s}, {d}, {s}, {d});\n", .{ linked.root, linked.ip_idx, path, slice.first, len, slice.array_len }, null);
        } else clr_allocator.allocPrint(allocator, "    refinements.addGlobalPart({d}, {d}, {s});\n", .{ linked.root, linked.ip_idx, path }, null);
        result.appendSlice(allocator, line) catch @panic("out of memory");
    }
    // Linking pointers can merge the elements of an array, which needs their states
    for (optionals) |linked| {
        const start = clr_allocator.allocPrint(allocator, "    refinements.setNestedOptionals({d}, {s}, &.{{ ", .{ linked.root, formatLocation(linked.loc) }, null);
        result.appendSlice(allocator, start) catch @panic("out of memory");
        for (linked.optionals, 0..) |optional, i| {
            if (i != 0) result.appendSlice(allocator, ", ") catch @panic("out of memory");
            result.appendSlice(allocator, formatNestedOptional(optional)) catch @panic("out of memory");
        }
        result.appendSlice(allocator, " });\n") catch @panic("out of memory");
    }
    // These refer to the parts
    for (targets) |target| {
        const line = clr_allocator.allocPrint(allocator, "    refinements.setGlobalTarget({d}, {d}, {});\n", .{ target.root, target.ip_idx, target.merge }, null);
        result.appendSlice(allocator, line) catch @panic("out of memory");
    }
    for (nested) |linked| {
        const start = clr_allocator.allocPrint(allocator, "    refinements.setNestedTargets({d}, &.{{ ", .{linked.root}, null);
        result.appendSlice(allocator, start) catch @panic("out of memory");
        for (linked.targets, 0..) |target, i| {
            if (i != 0) result.appendSlice(allocator, ", ") catch @panic("out of memory");
            result.appendSlice(allocator, formatNestedTarget(target)) catch @panic("out of memory");
        }
        result.appendSlice(allocator, " });\n") catch @panic("out of memory");
    }
    return result.items;
}

/// Format ChildInfo union for code generation
fn formatChildInfo(children: clr.ChildInfo) []const u8 {
    const allocator = clr_allocator.allocator();
    return switch (children) {
        .scalar => ".{ .scalar = {} }",
        .null => ".{ .@\"null\" = {} }",
        .struct_fields => |fields| blk: {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            buf.appendSlice(allocator, ".{ .struct_fields = &.{ ") catch @panic("OOM");
            for (fields, 0..) |field, i| {
                if (i > 0) buf.appendSlice(allocator, ", ") catch @panic("OOM");
                const field_str = if (field) |f|
                    clr_allocator.allocPrint(allocator, "{d}", .{f}, null)
                else
                    "null";
                buf.appendSlice(allocator, field_str) catch @panic("OOM");
            }
            buf.appendSlice(allocator, " } }") catch @panic("OOM");
            break :blk buf.items;
        },
        .union_field => |uf| blk: {
            const active_str = if (uf.active_field_index) |idx|
                clr_allocator.allocPrint(allocator, "@as(?usize, {d})", .{idx}, null)
            else
                "null";
            const field_value_str = if (uf.field_value_ip_idx) |idx|
                clr_allocator.allocPrint(allocator, "@as(?u32, {d})", .{idx}, null)
            else
                "null";
            break :blk clr_allocator.allocPrint(allocator, ".{{ .union_field = .{{ .active_field_index = {s}, .num_fields = {d}, .field_value_ip_idx = {s} }} }}", .{ active_str, uf.num_fields, field_value_str }, null);
        },
    };
}

/// Generate epilogue with imports and main function
pub fn epilogue(entrypoint_index: u32, return_type: ?[]const u8, param_types: []const []const u8) []u8 {
    return epilogueNamed("pub fn main", entrypoint_index, return_type, param_types);
}

/// What `emitExported` leaves out: the imports, the globals, and `main` of the program if it has one.
pub fn epilogueExported(entrypoint_index: ?u32, return_type: ?[]const u8, param_types: []const []const u8) []const u8 {
    if (entrypoint_index) |idx| return epilogueNamed("fn runMain", idx, return_type, param_types);
    return clr_allocator.allocPrint(clr_allocator.allocator(), "{s}\n{s}", .{ epilogue_imports, formatGlobalDefs() }, formatGlobalDefs().len + 1024);
}

const epilogue_imports =
    \\const std = @import("std");
    \\const clr = @import("clr");
    \\const Context = clr.Context;
    \\const Inst = clr.Inst;
    \\const Refinements = clr.Refinements;
    \\const Gid = clr.Gid;
    \\const Src = clr.Src;
    \\const State = clr.State;
    \\
;

/// The start of the generated analyzer for a program with exported functions: the table of these functions, and
/// what they can find in globals.
pub fn emitExported(
    functions: []const clr.ExportedFunction,
    variables: []const clr.GlobalInfo,
    has_main: bool,
    /// The generated functions and types
    texts: []const []const u8,
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *clr.FieldHashMap,
    ip: *const InternPool,
) []const u8 {
    const allocator = clr_allocator.allocator();
    var table: Text = .{};
    table.add("const exported_functions = [_]clr.exported.Function{\n");
    for (functions) |function| {
        table.print("    .{{ .name = \"{s}\", .file = \"{s}\", .line = {d}, .run = &fn_{d}, .param_types = &.{{", .{ function.name, function.file, function.line, function.func_index }, function.name.len + function.file.len + 256);
        for (function.param_types, 0..) |param_type, i| {
            if (i > 0) table.add(", ");
            table.add(param_type);
        }
        table.add("}, .return_type = ");
        table.add(function.return_type);
        table.add(" },\n");
    }
    table.add("};\n\nconst exported_program: clr.exported.Program = .{\n    .getName = &getName,\n    .getFieldId = &getFieldId,\n    .getType = &getType,\n    .initGlobals = &initGlobals,\n");
    table.add(if (has_main) "    .main = &runMain,\n" else "    .main = null,\n");
    table.add("    .variables = &.{\n");
    for (variables) |variable| {
        const nav_type: InternPool.Index = @enumFromInt(variable.variable_type.?); // the caller only passes variables
        const ty = typeToStringForGlobal(allocator, ip, nav_type);
        table.print("        .{{ .ip_idx = {d}, .ty = {s} }},\n", .{ variable.ip_idx, ty }, ty.len + 64);
    }
    table.add("    },\n};\n\n");

    // Describe the types that are only named, and those that these descriptions name in turn
    var described: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    addNamedTypes(&described, table.list.items);
    for (texts) |text| addNamedTypes(&described, text);
    table.add("fn getType(type_id: u32) ?*const clr.Type {\n    return switch (type_id) {\n");
    var next: usize = 0;
    while (next < described.count()) : (next += 1) {
        const type_id = described.keys()[next];
        const type_str = typeToString(name_map, field_map, allocator, ip, @enumFromInt(type_id));
        addNamedTypes(&described, type_str);
        table.print("        {d} => &{s},\n", .{ type_id, type_str }, type_str.len + 64);
    }
    table.add("        else => null,\n    };\n}\n\n");

    const parts_init = formatGlobalParts(clr.linkedGlobalParts(allocator), clr.linkedNestedOptionals(), clr.linkedGlobalTargets(), clr.linkedNestedTargets());
    table.add("fn initGlobals(allocator: std.mem.Allocator, ctx: *Context) Refinements {\n");
    if (clr.getGlobalsCount() > 0) {
        table.add(if (parts_init.len > 0) "    var refinements" else "    const refinements");
        table.add(" = Refinements.initWithGlobals(allocator, ctx, &global_defs);\n");
        table.add(parts_init);
        table.add("    return refinements;\n}\n\n");
    } else {
        table.add("    _ = ctx;\n    return Refinements.init(allocator);\n}\n\n");
    }
    table.add("pub fn main() void {\n    clr.exported.runAll(&exported_program, &exported_functions);\n}\n\n");
    return table.list.items;
}

/// Collects generated code.
const Text = struct {
    list: std.ArrayListUnmanaged(u8) = .empty,

    fn add(self: *Text, text: []const u8) void {
        self.list.appendSlice(clr_allocator.allocator(), text) catch @panic("out of memory");
    }

    fn print(self: *Text, comptime format: []const u8, args: anytype, size_hint: usize) void {
        self.add(clr_allocator.allocPrint(clr_allocator.allocator(), format, args, size_hint));
    }
};

/// Add the types that a description only refers to by their index.
pub fn addNamedTypes(types: *std.AutoArrayHashMapUnmanaged(u32, void), text: []const u8) void {
    const prefix = ".{ .recursive = ";
    var rest = text;
    while (std.mem.indexOf(u8, rest, prefix)) |start| {
        rest = rest[start + prefix.len ..];
        var type_id: u32 = 0;
        var len: usize = 0;
        while (rest[len] >= '0' and rest[len] <= '9') : (len += 1) type_id = type_id * 10 + (rest[len] - '0');
        types.put(clr_allocator.allocator(), type_id, {}) catch @panic("out of memory");
    }
}

fn formatGlobalDefs() []const u8 {
    var global_defs_str: std.ArrayListUnmanaged(u8) = .empty;
    // Generate the global_defs array from registered globals
    global_defs_str.appendSlice(clr_allocator.allocator(), "const global_defs = [_]clr.GlobalDef{") catch @panic("out of memory");
    var it = clr.getGlobalsIterator();
    while (it.next()) |g| {
        // Format location info
        const loc_str = if (g.loc) |loc| formatLocation(loc) else ".{}";

        // Format children info
        const children_str = formatChildInfo(g.children);

        // Format type_id (optional - only for struct/union globals)
        const type_id_str = if (g.type_id) |tid|
            clr_allocator.allocPrint(clr_allocator.allocator(), ", .type_id = {d}", .{tid}, null)
        else
            "";

        const entry = clr_allocator.allocPrint(clr_allocator.allocator(), "\n    .{{ .ip_idx = {d}, .ty = {s}{s}, .loc = {s}, .children = {s} }},", .{ g.ip_idx, g.type_str, type_id_str, loc_str, children_str }, null);
        global_defs_str.appendSlice(clr_allocator.allocator(), entry) catch @panic("out of memory");
    }
    global_defs_str.appendSlice(clr_allocator.allocator(), "\n};\n") catch @panic("out of memory");
    return global_defs_str.items;
}

/// `declaration` is how the generated function starts.
fn epilogueNamed(declaration: []const u8, entrypoint_index: u32, return_type: ?[]const u8, param_types: []const []const u8) []u8 {
    const globals_count = clr.getGlobalsCount();
    const global_defs = formatGlobalDefs();

    const parts_init = formatGlobalParts(
        clr.linkedGlobalParts(clr_allocator.allocator()),
        clr.linkedNestedOptionals(),
        clr.linkedGlobalTargets(),
        clr.linkedNestedTargets(),
    );

    // Generate the return slot initialization
    const return_slot_init = if (return_type) |rt|
        clr_allocator.allocPrint(clr_allocator.allocator(),
            \\    const return_type: clr.Type = {s};
            \\    const return_ref = clr.typeToRefinement(return_type, &refinements) catch Refinements.Refinement{{ .scalar = .{{}} }};
            \\    const return_gid = refinements.appendEntity(return_ref) catch 0;
            \\    clr.splatInitEntrypointReturnSlot(&refinements, return_gid, &ctx);
        , .{rt}, null)
    else
        @panic("entrypoint must have return type");

    // The entrypoint can take the process's initial state, which nothing in the program creates
    var args_init: std.ArrayListUnmanaged(u8) = .empty;
    if (param_types.len > 0) {
        args_init.appendSlice(clr_allocator.allocator(), "\n    const args = [_]Gid{\n") catch @panic("out of memory");
        for (param_types) |param_type| {
            const arg = clr_allocator.allocPrint(clr_allocator.allocator(), "        clr.initEntrypointArg(&refinements, {s}),\n", .{param_type}, param_type.len + 64);
            args_init.appendSlice(clr_allocator.allocator(), arg) catch @panic("out of memory");
        }
        args_init.appendSlice(clr_allocator.allocator(), "    };") catch @panic("out of memory");
    }
    const args_ref = if (param_types.len > 0) "&args" else "&.{}";

    // Choose init function based on whether we have globals
    const init_call = if (globals_count > 0)
        "    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);"
    else
        "    var refinements = Refinements.init(allocator);";

    return clr_allocator.allocPrint(clr_allocator.allocator(),
        \\const std = @import("std");
        \\const clr = @import("clr");
        \\const Context = clr.Context;
        \\const Inst = clr.Inst;
        \\const Refinements = clr.Refinements;
        \\const Gid = clr.Gid;
        \\const Src = clr.Src;
        \\const State = clr.State;
        \\
        \\{s}
        \\var writer_buf: [4096]u8 = undefined;
        \\var file_writer: clr.FileWriter = undefined;
        \\
        \\{s}() void {{
        \\    var gpa: clr.DebugAllocator = .init;
        \\    defer _ = gpa.deinit();
        \\    const allocator = gpa.allocator();
        \\    clr.initAnalyses(allocator) catch |err| {{
        \\        std.debug.print("Error: {{}}\\n", .{{err}});
        \\        std.process.exit(1);
        \\    }};
        \\    defer clr.deinitAnalyses();
        \\    file_writer = clr.stdoutWriter(&writer_buf);
        \\    defer file_writer.interface.flush() catch {{}};
        \\    var ctx = Context.init(allocator, &file_writer.interface);
        \\    defer ctx.deinit();
        \\    ctx.getName = &getName;
        \\    ctx.getFieldId = &getFieldId;
        \\
        \\{s}
        \\    defer refinements.deinit();
        \\{s}{s}{s}
        \\
        \\    _ = fn_{d}(&ctx, &refinements, return_gid, {s}) catch |err| {{
        \\        std.debug.print("Error: {{}}\\n", .{{err}});
        \\        file_writer.interface.flush() catch {{}};
        \\        std.process.exit(1);
        \\    }};
        \\    refinements.testValid(0);
        \\    clr.finalizeAnalyses(&ctx, &refinements) catch |err| {{
        \\        std.debug.print("Error: {{}}\\n", .{{err}});
        \\        file_writer.interface.flush() catch {{}};
        \\        std.process.exit(1);
        \\    }};
        \\}}
        \\
    , .{ global_defs, declaration, init_call, parts_init, return_slot_init, args_init.items, entrypoint_index, args_ref }, global_defs.len + parts_init.len + return_slot_init.len + args_init.items.len + 4096);
}

/// Generate a stub function for a missing call target
pub fn generateStub(func_index: u32, arity: u32, fqn: []const u8) []u8 {
    _ = arity; // Unified signature always uses args slice

    // FnInterpreter signature: *Context, *Refinements, Gid, []const Gid
    // Mark return value as defined - unresolved functions may return initialized values
    // (syscall wrappers, etc.). Conservative assumption avoids false positives.
    return clr_allocator.allocPrint(clr_allocator.allocator(),
        \\fn fn_{d}(ctx: *Context, refinements: *Refinements, return_gid: Gid, _: []const Gid) anyerror!Gid {{
        \\    // stubbed: {s}
        \\    std.debug.print("WARNING: call to intercepted function {s}\\n", .{{}});
        \\    ctx.dumpStackTrace();
        \\    clr.splatInit(refinements, return_gid, ctx, .defined);
        \\    return return_gid;
        \\}}
        \\
    , .{ func_index, fqn, fqn }, null);
}

// =============================================================================
// Compile-Time Function Interception
// =============================================================================
//
// Functions that will be intercepted at runtime should be stubbed at compile
// time to avoid generating full AIR for stdlib internals (syscalls, etc.).
// =============================================================================

/// Check if FQN contains pattern (simple substring search, no stdlib calls)
fn containsPattern(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    if (needle.len == 0) return true;

    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.mem.eql(u8, haystack[i..][0..needle.len], needle)) {
            return true;
        }
    }
    return false;
}

/// Functions on file descriptors that fd_safety always intercepts. These are whole names, because
/// `Io.File.close` is intercepted but `Io.File.closeMany` isn't. Keep in sync with lib/analysis/gates.zig.
/// Functions of libc aren't listed: they have no body to replace.
const intercepted_fd_functions = [_][]const u8{
    "posix.openat",              "posix.openatZ",              "posix.read",
    "os.linux.open",             "os.linux.openat",            "os.linux.close",
    "os.linux.read",             "os.linux.write",             "os.linux.pread",
    "os.linux.pwrite",           "os.linux.socket",            "os.linux.accept",
    "os.linux.accept4",          "os.linux.pipe",              "os.linux.pipe2",
    "os.linux.dup",              "os.linux.dup2",              "os.linux.dup3",
    "os.linux.epoll_create",     "os.linux.epoll_create1",     "os.linux.flock",
    "os.linux.errno",            "Io.Threaded.closeFd",        "Io.Threaded.dup2",
    "Io.Threaded.pipe2",         "Io.Dir.openFile",            "Io.Dir.createFile",
    "Io.Dir.openDir",            "Io.Dir.createDirPathOpen",   "Io.Dir.close",
    "Io.File.close",             "Io.net.Socket.close",        "Io.net.Stream.close",
    "Io.net.IpAddress.bind",     "Io.net.IpAddress.listen",    "Io.net.IpAddress.connect",
    "Io.net.UnixAddress.listen", "Io.net.UnixAddress.connect", "Io.net.Server.accept",
};

fn isInterceptedFdFunction(fqn: []const u8) bool {
    // Generic functions, like errno, have a suffix for each instance
    const name = stripAnonSuffix(fqn);
    for (intercepted_fd_functions) |intercepted| {
        if (std.mem.eql(u8, name, intercepted)) return true;
    }
    return false;
}

/// Check if a function FQN matches patterns that will be intercepted at runtime.
pub fn shouldIntercept(fqn: []const u8) bool {
    // Allocator operations
    if (containsPattern(fqn, "mem.Allocator.create")) return true;
    if (containsPattern(fqn, "mem.Allocator.destroy")) return true;
    if (containsPattern(fqn, "mem.Allocator.alloc")) return true;
    if (containsPattern(fqn, "mem.Allocator.alignedAlloc")) return true;
    if (containsPattern(fqn, "mem.Allocator.free")) return true;
    if (containsPattern(fqn, "mem.Allocator.realloc")) return true;
    if (containsPattern(fqn, "mem.Allocator.resize")) return true;
    if (containsPattern(fqn, "mem.Allocator.remap")) return true;
    if (containsPattern(fqn, "mem.Allocator.dupe")) return true;
    // Arena operations
    if (containsPattern(fqn, "ArenaAllocator.init")) return true;
    if (containsPattern(fqn, "ArenaAllocator.deinit")) return true;
    if (containsPattern(fqn, "ArenaAllocator.allocator")) return true;
    // Posix operations (dive into syscalls)
    if (isInterceptedFdFunction(fqn)) return true;
    // Formatter functions (comptime format string pattern)
    if (containsPattern(fqn, "fmt.format")) return true;
    if (containsPattern(fqn, "fmt.bufPrint")) return true;
    if (containsPattern(fqn, "fmt.count")) return true;
    if (containsPattern(fqn, "log.scoped")) return true;
    if (containsPattern(fqn, "log.default")) return true;
    return false;
}

/// Generate a stub for a function that will be intercepted at runtime.
/// Body panics - if executed, runtime interception failed (pattern drift).
pub fn generateInterceptedStub(func_index: u32, fqn: []const u8) []u8 {
    return clr_allocator.allocPrint(clr_allocator.allocator(),
        \\// Intercepted: {s}
        \\fn fn_{d}(_: *Context, _: *Refinements, _: Gid, _: []const Gid) anyerror!Gid {{
        \\    @panic("intercepted stub executed: {s} - runtime interception failed, check for pattern drift");
        \\}}
        \\
    , .{ fqn, func_index, fqn }, null);
}

const CallTarget = @import("clr.zig").CallTarget;

test {
    @import("std").testing.refAllDecls(@import("codegen_test.zig"));
    @import("std").testing.refAllDecls(@import("counted_loops_test.zig"));
    @import("std").testing.refAllDecls(@import("InternPoolIndexSet_test.zig"));
    @import("std").testing.refAllDecls(@import("allocator.zig"));
}
