const std = @import("std");
const codegen = @import("codegen.zig");
const clr_allocator = @import("allocator.zig");
const compiler = @import("compiler");
const Air = compiler.Air;
const InternPool = compiler.InternPool;
const Tag = Air.Inst.Tag;
const Data = Air.Inst.Data;

// Test AllocatorVTable that wraps page_allocator for unit testing.
// We use page_allocator instead of testing.allocator because:
// 1. Tests may run in parallel with shared global allocator state
// 2. The clr_allocator manages its own arena lifetime
const page_allocator = std.heap.page_allocator;

fn testAlloc(_: ?[*]u8, len: usize, alignment: usize, ret_addr: usize) callconv(.c) ?[*]u8 {
    return @ptrCast(page_allocator.rawAlloc(len, @enumFromInt(alignment), ret_addr));
}

fn testResize(_: ?[*]u8, ptr: ?[*]u8, len: usize, alignment: usize, new_len: usize, ret_addr: usize) callconv(.c) bool {
    return page_allocator.rawResize(ptr.?[0..len], @enumFromInt(alignment), new_len, ret_addr);
}

fn testRemap(_: ?[*]u8, ptr: ?[*]u8, len: usize, alignment: usize, new_len: usize, ret_addr: usize) callconv(.c) ?[*]u8 {
    return page_allocator.rawRemap(ptr.?[0..len], @enumFromInt(alignment), new_len, ret_addr);
}

fn testFree(_: ?[*]u8, ptr: ?[*]u8, len: usize, alignment: usize, ret_addr: usize) callconv(.c) void {
    return page_allocator.rawFree(ptr.?[0..len], @enumFromInt(alignment), ret_addr);
}

const test_avt: clr_allocator.AllocatorVTable = .{
    .alloc = testAlloc,
    .resize = testResize,
    .remap = testRemap,
    .free = testFree,
};

var test_allocator_initialized: std.atomic.Value(bool) = .init(false);

fn initTestAllocator() void {
    // Use compare-exchange for thread-safe initialization
    if (test_allocator_initialized.cmpxchgStrong(false, true, .acquire, .monotonic) == null) {
        clr_allocator.init(&test_avt);
    }
}

fn deinitTestAllocator() void {
    // No-op: Don't deinit since tests may run in parallel sharing the allocator.
    // Memory will be reclaimed when the test process exits.
}

// Dummy InternPool pointer for tests that don't need it
const dummy_ip: *const InternPool = @ptrFromInt(0x1000);

const clr = @import("clr.zig");

/// Placeholder for tests that don't look at the instruction's type.
const no_type: @FieldType(@FieldType(Data, "ty_op"), "ty") = .{ .ip_index = .none };

// Empty field map for tests that don't need field mappings
var empty_field_map: clr.FieldHashMap = .empty;

/// Create a test FnInfo with default/test values
fn testFnInfo(
    arena: std.mem.Allocator,
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *clr.FieldHashMap,
    tags: []const Tag,
    data: []const Data,
    extra: []const u32,
    param_names: []const []const u8,
) codegen.FnInfo {
    return .{
        .arena = arena,
        .name_map = name_map,
        .field_map = field_map,
        .ip = dummy_ip,
        .tags = tags,
        .data = data,
        .extra = extra,
        .param_names = param_names,
    };
}

/// Check if name_map contains a specific name (by value, not key)
fn nameMapContains(name_map: *std.AutoHashMapUnmanaged(u32, []const u8), name: []const u8) bool {
    var it = name_map.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.value_ptr.*, name)) {
            return true;
        }
    }
    return false;
}

test "instLine for dbg_stmt" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .dbg_stmt = .{ .line = 10, .column = 5 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .dbg_stmt, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .dbg_stmt = .{ .line = 10, .column = 5 } });\n", result);
}

test "instLine for arg" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{"test_param"});
    const result = codegen._instLine(&info, .arg, datum, 0, null);

    // Name "test_param" gets registered with a hash-based ID
    // Now uses args[N] for unified slice signature
    try std.testing.expect(std.mem.startsWith(u8, result, "    try Inst.apply(state, 0, .{ .arg = .{ .value = args[0], .name_id = "));
    try std.testing.expect(nameMapContains(&name_map, "test_param"));
}

test "instLine for arg with sequential zir_param_index uses arg counter" {
    // Normal case: zir_param_index values are sequential (0, 1, 2).
    // The arg_counter should track these correctly.
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const param_names = &[_][]const u8{ "a", "b", "c" };
    var arg_counter: u32 = 0;

    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, param_names);

    // First arg: zir_param_index=0, should become args[0]
    const datum0: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 0 } };
    const result0 = codegen._instLine(&info, .arg, datum0, 0, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result0, "    try Inst.apply(state, 0, .{ .arg = .{ .value = args[0], .name_id = "));

    // Second arg: zir_param_index=1, should become args[1]
    const datum1: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 1 } };
    const result1 = codegen._instLine(&info, .arg, datum1, 1, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result1, "    try Inst.apply(state, 1, .{ .arg = .{ .value = args[1], .name_id = "));

    // Third arg: zir_param_index=2, should become args[2]
    const datum2: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 2 } };
    const result2 = codegen._instLine(&info, .arg, datum2, 2, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result2, "    try Inst.apply(state, 2, .{ .arg = .{ .value = args[2], .name_id = "));

    try std.testing.expectEqual(@as(u32, 3), arg_counter);

    // Verify all names were registered in the map
    try std.testing.expect(nameMapContains(&name_map, "a"));
    try std.testing.expect(nameMapContains(&name_map, "b"));
    try std.testing.expect(nameMapContains(&name_map, "c"));
}

test "instLine for arg with non-sequential zir_param_index uses sequential arg counter" {
    // When comptime params are present, zir_param_index can have gaps (e.g., 0, 2, 3).
    // The arg_counter ensures we generate sequential arg references (arg0, arg1, arg2)
    // while still using zir_param_index for name lookup.
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // Simulate 3 runtime args with zir_param_index 0, 2, 3 (gap at 1 = comptime param)
    const param_names = &[_][]const u8{ "self", "comptime_skip", "byte_count", "return_address" };
    var arg_counter: u32 = 0;

    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, param_names);

    // First arg: zir_param_index=0, should become args[0]
    const datum0: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 0 } };
    const result0 = codegen._instLine(&info, .arg, datum0, 0, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result0, "    try Inst.apply(state, 0, .{ .arg = .{ .value = args[0], .name_id = "));

    // Second arg: zir_param_index=2 (skipped 1), should become args[1]
    const datum1: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 2 } };
    const result1 = codegen._instLine(&info, .arg, datum1, 1, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result1, "    try Inst.apply(state, 1, .{ .arg = .{ .value = args[1], .name_id = "));

    // Third arg: zir_param_index=3, should become args[2]
    const datum2: Data = .{ .arg = .{ .ty = no_type, .zir_param_index = 3 } };
    const result2 = codegen._instLine(&info, .arg, datum2, 2, &arg_counter);
    try std.testing.expect(std.mem.startsWith(u8, result2, "    try Inst.apply(state, 2, .{ .arg = .{ .value = args[2], .name_id = "));

    // Counter should be at 3 after processing 3 args
    try std.testing.expectEqual(@as(u32, 3), arg_counter);

    // Verify correct names were registered (self, byte_count, return_address - not comptime_skip)
    try std.testing.expect(nameMapContains(&name_map, "self"));
    try std.testing.expect(nameMapContains(&name_map, "byte_count"));
    try std.testing.expect(nameMapContains(&name_map, "return_address"));
}

test "instLine for ret_safe with source" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31));
    const datum: Data = .{ .un_op = operand_ref };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .ret_safe, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .ret_safe = .{ .src = .{ .inst = 5 } } });\n", result);
}

test "instLine for alloc" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // alloc uses datum.ty which is a pointer type - use well-known manyptr_u8_type
    const datum: Data = .{ .ty = .{ .ip_index = .manyptr_u8_type } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .alloc, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });\n", result);
}

test "instLine for store" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const ptr_ref: Ref = @enumFromInt(@as(u32, 3) | (1 << 31));
    const val_ref: Ref = @enumFromInt(@as(u32, 4) | (1 << 31));
    const datum: Data = .{ .bin_op = .{ .lhs = ptr_ref, .rhs = val_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .store, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .store = .{ .ptr = .{ .inst = 3 }, .src = .{ .inst = 4 } } });\n", result);
}

test "instLine for load" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31));
    const datum: Data = .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = operand_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .load, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .load = .{ .ptr = .{ .inst = 5 } } });\n", result);
}

test "generateFunction produces complete function" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const tags: []const Tag = &.{ .alloc, .dbg_stmt, .load, .ret_safe };
    const load_ref: Ref = @enumFromInt(@as(u32, 0) | (1 << 31));
    const ret_ref: Ref = @enumFromInt(@as(u32, 2) | (1 << 31));
    const data: []const Data = &.{
        .{ .ty = .{ .ip_index = .manyptr_u8_type } }, // alloc needs pointer type
        .{ .dbg_stmt = .{ .line = 1, .column = 3 } },
        .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = load_ref } },
        .{ .un_op = ret_ref },
    };
    // extra array format: extra[0] = block_index, extra[block_index] = body_len,
    // extra[block_index+1..] = body instruction indices
    // For 4 instructions (0,1,2,3) all in main body: block_index=1, body_len=4, indices=[0,1,2,3]
    const extra: []const u32 = &.{ 1, 4, 0, 1, 2, 3 };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, tags, data, extra, &.{});
    const result = codegen.generateFunction(42, "test.main", &info, 10, "test.zig");

    const expected =
        \\fn fn_42(ctx: *Context, refinements: *Refinements, return_gid: Gid, _: []const Gid) anyerror!Gid {
        \\    ctx.meta.file = "test.zig";
        \\    ctx.base_line = 10;
        \\    try ctx.push_fn("test.main");
        \\    defer ctx.pop_fn();
        \\
        \\    const results = try Inst.make_results_list(ctx.allocator, 4);
        \\    defer Inst.clear_results_list(results, ctx.allocator);
        \\
        \\    var early_returns: @import("std").ArrayListUnmanaged(State) = .empty;
        \\    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
        \\
        \\    const base_gid: Gid = @intCast(refinements.list.items.len);
        \\    const state = State{ .ctx = ctx, .results = results, .refinements = refinements, .return_gid = return_gid, .base_gid = base_gid, .early_returns = &early_returns };
        \\
        \\    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
        \\    try Inst.apply(state, 1, .{ .dbg_stmt = .{ .line = 1, .column = 3 } });
        \\    try Inst.apply(state, 2, .{ .load = .{ .ptr = .{ .inst = 0 } } });
        \\    try Inst.apply(state, 3, .{ .ret_safe = .{ .src = .{ .inst = 2 } } });
        \\    try Inst.mergeEarlyReturns(state);
        \\    try Inst.onFinish(state);
        \\    refinements.testValid(base_gid);
        \\    return return_gid;
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

test "epilogue passes a value for each parameter of the entrypoint" {
    initTestAllocator();
    defer deinitTestAllocator();

    const result = codegen.epilogue(123, ".{ .void = {} }", &.{ ".{ .scalar = .{} }", ".{ .allocator = .{ .type_id = 7 } }" });

    try std.testing.expect(std.mem.indexOf(u8, result,
        \\    const args = [_]Gid{
        \\        clr.initEntrypointArg(&refinements, .{ .scalar = .{} }),
        \\        clr.initEntrypointArg(&refinements, .{ .allocator = .{ .type_id = 7 } }),
        \\    };
        \\
        \\    _ = fn_123(&ctx, &refinements, return_gid, &args) catch |err| {
        \\
    ) != null);
}

test "epilogue generates correct output with typed return slot" {
    initTestAllocator();
    defer deinitTestAllocator();

    const result = codegen.epilogue(123, ".{ .ty = .{ .scalar = .{} } }", &.{});

    const expected =
        \\const std = @import("std");
        \\const clr = @import("clr");
        \\const Context = clr.Context;
        \\const Inst = clr.Inst;
        \\const Refinements = clr.Refinements;
        \\const Gid = clr.Gid;
        \\const Src = clr.Src;
        \\const State = clr.State;
        \\
        \\const global_defs = [_]clr.GlobalDef{
        \\};
        \\
        \\var writer_buf: [4096]u8 = undefined;
        \\var file_writer: clr.FileWriter = undefined;
        \\
        \\pub fn main() void {
        \\    var gpa: clr.DebugAllocator = .init;
        \\    defer _ = gpa.deinit();
        \\    const allocator = gpa.allocator();
        \\    clr.initAnalyses(allocator) catch |err| {
        \\        std.debug.print("Error: {}\\n", .{err});
        \\        std.process.exit(1);
        \\    };
        \\    defer clr.deinitAnalyses();
        \\    file_writer = clr.stdoutWriter(&writer_buf);
        \\    defer file_writer.interface.flush() catch {};
        \\    var ctx = Context.init(allocator, &file_writer.interface);
        \\    defer ctx.deinit();
        \\    ctx.getName = &getName;
        \\    ctx.getFieldId = &getFieldId;
        \\
        \\    var refinements = Refinements.init(allocator);
        \\    defer refinements.deinit();
        \\    const return_type: clr.Type = .{ .ty = .{ .scalar = .{} } };
        \\    const return_ref = clr.typeToRefinement(return_type, &refinements) catch Refinements.Refinement{ .scalar = .{} };
        \\    const return_gid = refinements.appendEntity(return_ref) catch 0;
        \\    clr.splatInitEntrypointReturnSlot(&refinements, return_gid, &ctx);
        \\
        \\    _ = fn_123(&ctx, &refinements, return_gid, &.{}) catch |err| {
        \\        std.debug.print("Error: {}\\n", .{err});
        \\        file_writer.interface.flush() catch {};
        \\        std.process.exit(1);
        \\    };
        \\    refinements.testValid(0);
        \\    clr.finalizeAnalyses(&ctx, &refinements) catch |err| {
        \\        std.debug.print("Error: {}\\n", .{err});
        \\        file_writer.interface.flush() catch {};
        \\        std.process.exit(1);
        \\    };
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

// =============================================================================
// Name/Field Lookup Tests
// =============================================================================

test "emitGetName generates switch for name mappings" {
    initTestAllocator();
    defer deinitTestAllocator();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    name_map.put(clr_allocator.allocator(), 1, "foo") catch unreachable;

    const result = codegen.emitGetName(&name_map);

    const expected =
        \\pub fn getName(id: u32) []const u8 {
        \\    return switch (id) {
        \\        1 => "foo",
        \\        else => "unknown",
        \\    };
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

test "emitGetName generates default function for empty map" {
    initTestAllocator();
    defer deinitTestAllocator();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    const result = codegen.emitGetName(&name_map);

    const expected =
        \\pub fn getName(id: u32) []const u8 {
        \\    return switch (id) {
        \\        else => "unknown",
        \\    };
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

test "emitGetFieldId generates array lookup for field mappings" {
    initTestAllocator();
    defer deinitTestAllocator();

    var field_map: clr.FieldHashMap = .empty;
    // Type 100 has fields 0 -> name 5, 1 -> name 6
    field_map.put(clr_allocator.allocator(), .{ .type_id = 100, .field_index = 0 }, 5) catch unreachable;
    field_map.put(clr_allocator.allocator(), .{ .type_id = 100, .field_index = 1 }, 6) catch unreachable;

    const result = codegen.emitGetFieldId(&field_map);

    const expected =
        \\pub fn getFieldId(type_id: u32, field_index: u32) ?u32 {
        \\    const fields: []const u32 = switch (type_id) {
        \\        100 => &.{ 5, 6 },
        \\        else => return null,
        \\    };
        \\    return fields[field_index];
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

test "emitGetFieldId generates default function for empty map" {
    initTestAllocator();
    defer deinitTestAllocator();

    var field_map: clr.FieldHashMap = .empty;
    const result = codegen.emitGetFieldId(&field_map);

    const expected =
        \\pub fn getFieldId(type_id: u32, field_index: u32) ?u32 {
        \\    _ = type_id;
        \\    _ = field_index;
        \\    return null;
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

// =============================================================================
// FQN Detection Tests
// =============================================================================

test "isDebugFqn matches debug.* patterns" {
    try std.testing.expect(codegen.isDebugFqn("debug.print"));
    try std.testing.expect(codegen.isDebugFqn("debug.assert"));
    try std.testing.expect(!codegen.isDebugFqn("std.debug.print"));
    try std.testing.expect(!codegen.isDebugFqn("mem.Allocator.create"));
}

test "isAllocatorCreateFqn matches Allocator.create patterns" {
    // Patterns from investigation
    try std.testing.expect(codegen.isAllocatorCreateFqn("mem.Allocator.create__anon_3464"));
    try std.testing.expect(codegen.isAllocatorCreateFqn("std.mem.Allocator.create__anon_1234"));
    // Should not match destroy
    try std.testing.expect(!codegen.isAllocatorCreateFqn("mem.Allocator.destroy__anon_3470"));
    // Should not match other functions
    try std.testing.expect(!codegen.isAllocatorCreateFqn("debug.print"));
    try std.testing.expect(!codegen.isAllocatorCreateFqn("foo.create"));
}

test "isAllocatorDestroyFqn matches Allocator.destroy patterns" {
    // Patterns from investigation
    try std.testing.expect(codegen.isAllocatorDestroyFqn("mem.Allocator.destroy__anon_3470"));
    try std.testing.expect(codegen.isAllocatorDestroyFqn("std.mem.Allocator.destroy__anon_5678"));
    // Should not match create
    try std.testing.expect(!codegen.isAllocatorDestroyFqn("mem.Allocator.create__anon_3464"));
    // Should not match other functions
    try std.testing.expect(!codegen.isAllocatorDestroyFqn("debug.print"));
    try std.testing.expect(!codegen.isAllocatorDestroyFqn("foo.destroy"));
}

test "isHashMapHeaderFqn matches HashMapUnmanaged.header patterns" {
    try std.testing.expect(codegen.isHashMapHeaderFqn("hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).header"));
    try std.testing.expect(codegen.isHashMapHeaderFqn("std.hash_map.Custom([]const u8,u32,hash_map.StringContext,80).header"));
    try std.testing.expect(!codegen.isHashMapHeaderFqn("hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).capacity"));
    try std.testing.expect(!codegen.isHashMapHeaderFqn("array_hash_map.Custom(u32,u32,array_hash_map.AutoContext(u32),false).header"));
}

test "instLine for br with block and operand" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // br: block_inst = 3, operand = inst 8
    // Ref encoding: high bit set = instruction index, lower 31 bits = index
    const operand_ref: Air.Inst.Ref = @enumFromInt((1 << 31) | 8);
    const datum: Data = .{ .br = .{
        .block_inst = @enumFromInt(3),
        .operand = operand_ref,
    } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .br, datum, 9, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 9, .{ .br = .{ .block = 3, .src = .{ .inst = 8 } } });\n", result);
}

// =============================================================================
// TransferOp Tests (bitcast, unwrap_errunion_payload, optional_payload)
// =============================================================================

test "instLine for bit_cast" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 7) | (1 << 31));
    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = operand_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .bit_cast, datum, 0, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 0, .{ .bitcast = .{ .src = .{ .inst = 7 }, .ty = .{ .scalar = .{} } } });\n", result);
}

test "instLine for unwrap_errunion_payload" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 4) | (1 << 31));
    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = operand_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .unwrap_errunion_payload, datum, 5, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 5, .{ .unwrap_errunion_payload = .{ .src = .{ .inst = 4 } } });\n", result);
}

test "instLine for optional_payload" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 3) | (1 << 31));
    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = operand_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .optional_payload, datum, 6, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 6, .{ .optional_payload = .{ .src = .{ .inst = 3 } } });\n", result);
}

// =============================================================================
// DbgVar Tests (dbg_var_ptr, dbg_var_val, dbg_arg_inline)
// =============================================================================

fn makeExtraWithString(comptime s: []const u8) []const u32 {
    // Pack string into u32 array with null terminator
    const len_with_null = s.len + 1;
    const word_count = (len_with_null + 3) / 4;
    // Use comptime to create a static array
    const result = comptime blk: {
        var arr: [word_count]u32 = @splat(0);
        const bytes: [*]u8 = @ptrCast(&arr);
        @memcpy(bytes[0..s.len], s);
        // bytes[s.len] is already 0 from zero-init
        break :blk arr;
    };
    return &result;
}

test "instLine for dbg_var_ptr" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 2) | (1 << 31));
    // pl_op: operand is ptr, payload is index into extra for name string
    const extra = makeExtraWithString("my_var");
    const datum: Data = .{ .pl_op = .{ .operand = operand_ref, .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const result = codegen._instLine(&info, .dbg_var_ptr, datum, 3, null);

    // Check prefix is correct and name was registered
    try std.testing.expect(std.mem.startsWith(u8, result, "    try Inst.apply(state, 3, .{ .dbg_var_ptr = .{ .ptr = 2, .name_id = "));
    try std.testing.expect(nameMapContains(&name_map, "my_var"));
}

test "instLine for dbg_var_val emits noop" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31));
    const extra = makeExtraWithString("value_var");
    const datum: Data = .{ .pl_op = .{ .operand = operand_ref, .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const result = codegen._instLine(&info, .dbg_var_val, datum, 6, null);

    // dbg_var_val sets name on target value instruction
    try std.testing.expect(std.mem.startsWith(u8, result, "    try Inst.apply(state, 6, .{ .dbg_var_val = .{ .ptr = 5, .name_id = "));
    try std.testing.expect(nameMapContains(&name_map, "value_var"));
}

test "instLine for dbg_arg_inline" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 1) | (1 << 31));
    const extra = makeExtraWithString("arg_name");
    const datum: Data = .{ .pl_op = .{ .operand = operand_ref, .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const result = codegen._instLine(&info, .dbg_arg_inline, datum, 2, null);

    // Check prefix is correct and name was registered
    try std.testing.expect(std.mem.startsWith(u8, result, "    try Inst.apply(state, 2, .{ .dbg_arg_inline = .{ .ptr = 1, .name_id = "));
    try std.testing.expect(nameMapContains(&name_map, "arg_name"));
}

// =============================================================================
// Conditional Branch Tests
// =============================================================================

// =============================================================================
// Missing Tag Tests - Simple/Unimplemented tags that emit .{}
// =============================================================================

test "instLine for unreach" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .no_op = {} };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .unreach, datum, 7, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 7, .{ .unreach = .{} });\n", result);
}

test "instLine for bit_and (BinOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .bin_op = .{ .lhs = .none, .rhs = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .bit_and, datum, 3, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 3, .{ .bit_and = .{ .lhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for cmp_eq (BinOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .bin_op = .{ .lhs = .none, .rhs = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .cmp_eq, datum, 4, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 4, .{ .cmp_eq = .{ .lhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for cmp_gt (BinOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .bin_op = .{ .lhs = .none, .rhs = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .cmp_gt, datum, 4, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 4, .{ .cmp_gt = .{ .lhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for cmp_lte (BinOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .bin_op = .{ .lhs = .none, .rhs = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .cmp_lte, datum, 4, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 4, .{ .cmp_lte = .{ .lhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for ctz (UnOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .ctz, datum, 2, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 2, .{ .ctz = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for sub (BinOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .bin_op = .{ .lhs = .none, .rhs = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .sub, datum, 5, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 5, .{ .sub = .{ .lhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } }, .is_exact = true } });\n", result);
}

test "instLine for is_non_err" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31));
    const datum: Data = .{ .un_op = operand_ref };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .is_non_err, datum, 6, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 6, .{ .is_non_err = .{ .src = .{ .inst = 5 } } });\n", result);
}

test "instLine for unwrap_errunion_err (UnOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = .none } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .unwrap_errunion_err, datum, 8, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 8, .{ .unwrap_errunion_err = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });\n", result);
}

test "instLine for add_with_overflow (OverflowOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // OverflowOp uses ty_pl where payload points to Bin in extra (lhs, rhs refs)
    // Create refs for lhs (inst 3) and rhs (inst 4)
    const Ref = Air.Inst.Ref;
    const lhs_ref: Ref = @enumFromInt(@as(u32, 3) | (1 << 31)); // inst 3
    const rhs_ref: Ref = @enumFromInt(@as(u32, 4) | (1 << 31)); // inst 4
    const extra: []const u32 = &.{ @intFromEnum(lhs_ref), @intFromEnum(rhs_ref) };

    const datum: Data = .{ .ty_pl = .{ .ty = no_type, .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const result = codegen._instLine(&info, .add_with_overflow, datum, 9, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 9, .{ .add_with_overflow = .{ .lhs = .{ .inst = 3 }, .rhs = .{ .inst = 4 } } });\n", result);
}

test "instLine for sub_with_overflow (OverflowOp)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // OverflowOp uses ty_pl where payload points to Bin in extra (lhs, rhs refs)
    const Ref = Air.Inst.Ref;
    const lhs_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31)); // inst 5
    const rhs_ref: Ref = @enumFromInt(@as(u32, 6) | (1 << 31)); // inst 6
    const extra: []const u32 = &.{ @intFromEnum(lhs_ref), @intFromEnum(rhs_ref) };

    const datum: Data = .{ .ty_pl = .{ .ty = no_type, .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const result = codegen._instLine(&info, .sub_with_overflow, datum, 10, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 10, .{ .sub_with_overflow = .{ .lhs = .{ .inst = 5 }, .rhs = .{ .inst = 6 } } });\n", result);
}

// =============================================================================
// Missing Tag Tests - is_non_null, is_null (UnOp payload)
// =============================================================================

test "instLine for is_non_null" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 4) | (1 << 31));
    const datum: Data = .{ .un_op = operand_ref };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .is_non_null, datum, 5, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 5, .{ .is_non_null = .{ .src = .{ .inst = 4 } } });\n", result);
}

test "instLine for is_null" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 3) | (1 << 31));
    const datum: Data = .{ .un_op = operand_ref };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .is_null, datum, 4, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 4, .{ .is_null = .{ .src = .{ .inst = 3 } } });\n", result);
}

// =============================================================================
// Missing Tag Tests - ret_ptr, ret_load
// =============================================================================

test "instLine for ret_load" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const ptr_ref: Ref = @enumFromInt(@as(u32, 0) | (1 << 31));
    const datum: Data = .{ .un_op = ptr_ref };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .ret_load, datum, 5, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 5, .{ .ret_load = .{ .ptr = 0 } });\n", result);
}

// =============================================================================
// Missing Tag Tests - struct_field_ptr, struct_field_val
// =============================================================================

test "instLine for struct_field_ptr_index_0" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const base_ref: Ref = @enumFromInt(@as(u32, 2) | (1 << 31));
    // struct_field_ptr uses ty_op: ty is result type (pointer to field), operand is base
    // Use .u8_type for a valid type reference
    const datum: Data = .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = base_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .struct_field_ptr_index_0, datum, 3, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 3, .{ .struct_field_ptr = .{ .base = .{ .inst = 2 }, .field_index = 0, .ty = .{ .scalar = .{} }, .type_id = 0 } });\n", result);
}

test "instLine for struct_field_ptr_index_1" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const base_ref: Ref = @enumFromInt(@as(u32, 1) | (1 << 31));
    // Use .u8_type for a valid type reference
    const datum: Data = .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = base_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .struct_field_ptr_index_1, datum, 4, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 4, .{ .struct_field_ptr = .{ .base = .{ .inst = 1 }, .field_index = 1, .ty = .{ .scalar = .{} }, .type_id = 0 } });\n", result);
}

test "instLine for get_union_tag" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const operand_ref: Ref = @enumFromInt(@as(u32, 5) | (1 << 31));
    const datum: Data = .{ .ty_op = .{ .ty = no_type, .operand = operand_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .get_union_tag, datum, 6, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 6, .{ .get_union_tag = .{ .operand = 5 } });\n", result);
}

test "instLine for block" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // block uses ty_pl: ty is the block's result type
    const datum: Data = .{ .ty_pl = .{ .ty = .fromInterned(.void_type), .payload = 0 } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .block, datum, 2, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 2, .{ .block = .{ .ty = .{ .void = {} } } });\n", result);
}

test "instLine for store (same as store)" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;
    const ptr_ref: Ref = @enumFromInt(@as(u32, 1) | (1 << 31));
    const val_ref: Ref = @enumFromInt(@as(u32, 2) | (1 << 31));
    const datum: Data = .{ .bin_op = .{ .lhs = ptr_ref, .rhs = val_ref } };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &.{}, &.{});
    const result = codegen._instLine(&info, .store, datum, 3, null);

    try std.testing.expectEqualStrings("    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 2 } } });\n", result);
}

// =============================================================================
// Conditional Branch Tests
// =============================================================================

test "generateFunction with simple cond_br block" {
    // Test a simple if statement:
    //   var x: u8 = undefined;
    //   if (cond) { x = 5; }
    //   return x;
    //
    // AIR structure:
    //   0: alloc              <- x
    //   1: store         <- x = undefined
    //   2: block              <- if block, body_len=5, body=[3,4,5,6,7]
    //   3: load (condition)
    //   4: store (x = 5) <- then body
    //   5: br                 <- then body
    //   6: br                 <- else body
    //   7: cond_br
    //   8: load               <- load x
    //   9: ret_safe           <- return x

    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const Ref = Air.Inst.Ref;

    // Build instruction arrays
    const tags: []const Tag = &.{
        .alloc, // 0: alloc for x
        .store, // 1: store undef to x
        .block, // 2: if block
        .load, // 3: load condition (inside block body)
        .store, // 4: store 5 to x (then branch)
        .br, // 5: br block (then branch)
        .br, // 6: br block (else branch)
        .cond_br, // 7: cond_br
        .load, // 8: load x (after block)
        .ret_safe, // 9: return
    };

    // Build refs for instructions
    const ref_0: Ref = @enumFromInt(@as(u32, 0) | (1 << 31)); // inst 0
    const ref_3: Ref = @enumFromInt(@as(u32, 3) | (1 << 31)); // inst 3
    const ref_8: Ref = @enumFromInt(@as(u32, 8) | (1 << 31)); // inst 8

    // Build data array
    const data: []const Data = &.{
        .{ .ty = .{ .ip_index = .manyptr_u8_type } }, // 0: alloc
        .{ .bin_op = .{ .lhs = ref_0, .rhs = .undef } }, // 1: store undef to x
        .{ .ty_pl = .{ .ty = no_type, .payload = 7 } }, // 2: block (payload=7 points to block body in extra)
        .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = .none } }, // 3: load condition
        .{ .bin_op = .{ .lhs = ref_0, .rhs = ref_3 } }, // 4: store to x (then)
        .{ .br = .{ .block_inst = @enumFromInt(2), .operand = .none } }, // 5: br block
        .{ .br = .{ .block_inst = @enumFromInt(2), .operand = .none } }, // 6: br block
        .{ .pl_op = .{ .operand = ref_3, .payload = 10 } }, // 7: cond_br (payload=10 points to extra[10])
        .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = ref_0 } }, // 8: load x
        .{ .un_op = ref_8 }, // 9: ret_safe
    };

    // Build extra array
    // The function's MAIN body is the top-level instructions [0, 1, 2, 8, 9].
    // Instructions 3 and 7 are directly in block 2's body.
    // Instructions 4, 5, 6 are inside cond_br 7's branches.
    //
    // extra[0] = block_index = 1 (where main body Block structure starts)
    // Main body at extra[1]:
    //   extra[1] = body_len = 5
    //   extra[2..7] = body indices = [0, 1, 2, 8, 9] (top-level instructions)
    // Block 2's body at extra[7]:
    //   extra[7] = body_len = 2
    //   extra[8..10] = body indices = [3, 7] (load condition, cond_br)
    // CondBr at extra[10]:
    //   extra[10] = then_body_len = 2
    //   extra[11] = else_body_len = 1
    //   extra[12] = branch_hints = 0
    //   extra[13..15] = then_body = [4, 5]
    //   extra[15] = else_body = [6]
    const extra: []const u32 = &.{
        1, // block_index for main body
        5, // body_len for main body
        0, 1, 2, 8, 9, // main body indices (top-level)
        2, // block 2's body_len
        3, 7, // block 2's body indices (load, cond_br)
        2, // then_body_len
        1, // else_body_len
        0, // branch_hints
        4, 5, // then body indices
        6, // else body indices
    };

    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, tags, data, extra, &.{});
    const result = codegen.generateFunction(42, "test.main", &info, 10, "test.zig");

    // Expected output:
    // 1. Branch functions should be generated for true/false branches (named by cond_br index)
    // 2. Main function includes block instruction and condition load
    // 3. cond_br branches (instructions 4,5,6) are in sub functions only

    const expected =
        \\fn fn_42_cond_br_false_7(state: State) anyerror!void {
        \\    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 3 } });
        \\    try Inst.apply(state, 6, .{ .br = .{ .block = 2, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
        \\}
        \\
        \\fn fn_42_cond_br_true_7(state: State) anyerror!void {
        \\    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = 3 } });
        \\    try Inst.apply(state, 4, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 3 } } });
        \\    try Inst.apply(state, 5, .{ .br = .{ .block = 2, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
        \\}
        \\
        \\fn fn_42(ctx: *Context, refinements: *Refinements, return_gid: Gid, _: []const Gid) anyerror!Gid {
        \\    ctx.meta.file = "test.zig";
        \\    ctx.base_line = 10;
        \\    try ctx.push_fn("test.main");
        \\    defer ctx.pop_fn();
        \\
        \\    const results = try Inst.make_results_list(ctx.allocator, 10);
        \\    defer Inst.clear_results_list(results, ctx.allocator);
        \\
        \\    var early_returns: @import("std").ArrayListUnmanaged(State) = .empty;
        \\    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
        \\
        \\    const base_gid: Gid = @intCast(refinements.list.items.len);
        \\    const state = State{ .ctx = ctx, .results = results, .refinements = refinements, .return_gid = return_gid, .base_gid = base_gid, .early_returns = &early_returns };
        \\
        \\    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
        \\    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 108, .ty = .{ .undefined = .{ .to = &.{ .scalar = .{} } } } } } } });
        \\    try Inst.apply(state, 2, .{ .block = .{ .ty = .{ .void = {} } } });
        \\    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });
        \\    try Inst.apply(state, 4, .{ .noop = .{} });
        \\    try Inst.apply(state, 5, .{ .noop = .{} });
        \\    try Inst.apply(state, 6, .{ .noop = .{} });
        \\    try Inst.cond_br(state, 7, fn_42_cond_br_true_7, fn_42_cond_br_false_7);
        \\    try Inst.apply(state, 8, .{ .load = .{ .ptr = .{ .inst = 0 } } });
        \\    try Inst.apply(state, 9, .{ .ret_safe = .{ .src = .{ .inst = 8 } } });
        \\    try Inst.mergeEarlyReturns(state);
        \\    try Inst.onFinish(state);
        \\    refinements.testValid(base_gid);
        \\    return return_gid;
        \\}
        \\
    ;
    try std.testing.expectEqualStrings(expected, result);
}

test "formatAllocatorType generates correct type string" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    // Test with type_id = 12345
    const result1 = codegen.formatAllocatorType(arena.allocator(), 12345);
    try std.testing.expectEqualStrings(".{ .allocator = .{ .type_id = 12345 } }", result1);

    // Test with type_id = 0
    const result2 = codegen.formatAllocatorType(arena.allocator(), 0);
    try std.testing.expectEqualStrings(".{ .allocator = .{ .type_id = 0 } }", result2);

    // Test with max u32
    const result3 = codegen.formatAllocatorType(arena.allocator(), 4294967295);
    try std.testing.expectEqualStrings(".{ .allocator = .{ .type_id = 4294967295 } }", result3);
}

test "formatHashMapType generates privileged type string" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectEqualStrings(
        ".{ .hashmap = .{ .type_id = 12345 } }",
        codegen.formatHashMapType(arena.allocator(), 12345),
    );
}

// =============================================================================
// Zig 0.17 tags - each one is translated to a tag that lib/tag.zig implements
// =============================================================================

fn expectInstLine(tag: Tag, datum: Data, extra: []const u32, expected: []const u8) !void {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    try std.testing.expectEqualStrings(expected, codegen._instLine(&info, tag, datum, 0, null));
}

fn instRef(index: u32) Air.Inst.Ref {
    return @enumFromInt(index | (1 << 31));
}

test "every cast that replaced bitcast is emitted as bitcast" {
    const casts = [_]Tag{
        .bit_cast,       .bit_cast_safe,  .ptr_cast,        .ptr_from_int,    .int_from_ptr, .error_cast,
        .error_from_int, .int_from_error, .union_from_enum, .array_to_vector,
    };
    for (casts) |cast| {
        try expectInstLine(
            cast,
            .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = instRef(7) } },
            &.{},
            "    try Inst.apply(state, 0, .{ .bitcast = .{ .src = .{ .inst = 7 }, .ty = .{ .scalar = .{} } } });\n",
        );
    }
}

test "int_cast is emitted as intcast" {
    const datum: Data = .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = instRef(7) } };
    try expectInstLine(.int_cast, datum, &.{}, "    try Inst.apply(state, 0, .{ .intcast = .{ .src = .{ .inst = 7 } } });\n");
    try expectInstLine(.int_cast_safe, datum, &.{}, "    try Inst.apply(state, 0, .{ .intcast_safe = .{ .src = .{ .inst = 7 } } });\n");
}

test "cmp_vector reads its operands from the extra data" {
    const datum: Data = .{ .ty_pl = .{ .ty = no_type, .payload = 1 } };
    const extra = [_]u32{ 99, @intFromEnum(instRef(1)), @intFromEnum(instRef(2)), 0 };
    const expected = "    try Inst.apply(state, 0, .{ .cmp_vector = .{ .lhs = .{ .inst = 1 }, .rhs = .{ .inst = 2 } } });\n";
    try expectInstLine(.cmp_vector, datum, &extra, expected);
    try expectInstLine(.cmp_vector_optimized, datum, &extra, expected);
}

test "div_ceil is emitted as div" {
    const datum: Data = .{ .bin_op = .{ .lhs = instRef(1), .rhs = instRef(2) } };
    const expected = "    try Inst.apply(state, 0, .{ .div = .{ .lhs = .{ .inst = 1 }, .rhs = .{ .inst = 2 } } });\n";
    try expectInstLine(.div_ceil, datum, &.{}, expected);
    try expectInstLine(.div_ceil_optimized, datum, &.{}, expected);
}

test "cmp_lte_errors_len compares its only operand with a defined value" {
    try expectInstLine(
        .cmp_lte_errors_len,
        .{ .un_op = instRef(3) },
        &.{},
        "    try Inst.apply(state, 0, .{ .cmp_lte = .{ .lhs = .{ .inst = 3 }, .rhs = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });\n",
    );
}

test "legalized vector element access" {
    try expectInstLine(
        .legalize_vec_elem_val,
        .{ .bin_op = .{ .lhs = instRef(1), .rhs = instRef(2) } },
        &.{},
        "    try Inst.apply(state, 0, .{ .array_elem_val = .{ .base = .{ .inst = 1 } } });\n",
    );
    try expectInstLine(
        .legalize_vec_store_elem,
        .{ .pl_op = .{ .operand = instRef(1), .payload = 0 } },
        &.{ @intFromEnum(instRef(2)), @intFromEnum(instRef(3)) },
        "    try Inst.apply(state, 0, .{ .vector_store_elem = .{} });\n",
    );
}

test "every AIR tag is implemented by lib/tag.zig or is known to be unsupported" {
    const lib_tags = @embedFile("lib_tag_source");
    for (std.enums.values(Tag)) |tag| {
        switch (tag) {
            // Handled outside of altName.
            .call, .call_always_tail, .call_never_tail, .call_never_inline => continue,
            // Only for SPIR-V, or for soft-float legalizations that the AIR backend doesn't enable.
            // The analyzer doesn't compile if one is ever emitted.
            .spirv_runtime_array_len, .legalize_compiler_rt_call => continue,
            else => {},
        }
        var buffer: [128]u8 = undefined;
        const field = try std.fmt.bufPrint(&buffer, "\n    {s}: ", .{codegen.altName(tag)});
        if (std.mem.indexOf(u8, lib_tags, field) == null) {
            std.debug.print("lib/tag.zig has no tag for AIR '{s}'\n", .{@tagName(tag)});
            return error.UnmappedTag;
        }
    }
}

test "stripAnonSuffix removes the suffix Zig adds to generic instances" {
    try std.testing.expectEqualStrings("mem.eql", codegen.stripAnonSuffix("mem.eql__func_4163"));
    try std.testing.expectEqualStrings("mem.eql", codegen.stripAnonSuffix("mem.eql"));
}

test "a reference to a deferred type can be used as the element of a region" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();

    try std.testing.expectEqualStrings("type_12_region", codegen.typeStringWithRegionMultiplicity(arena.allocator(), "type_12"));
}

test "isHashMapFqn matches the map itself, not types that belong to it or mention it" {
    const map = "hash_map.HashMap(u8,*u8,hash_map.AutoContext(u8),80)";
    try std.testing.expect(codegen.isHashMapFqn(map));
    try std.testing.expect(codegen.isHashMapFqn("hash_map.HashMap([]const u8," ++ map ++ ",hash_map.StringContext,80)"));
    try std.testing.expect(!codegen.isHashMapFqn(map ++ ".KV"));
    try std.testing.expect(!codegen.isHashMapFqn(map ++ ".Wrapper(u8)"));
    try std.testing.expect(!codegen.isHashMapFqn("array_list.Aligned(" ++ map ++ ",null)"));
    try std.testing.expect(!codegen.isHashMapFqn("hash_map.Custom(u8,*u8,hash_map.AutoContext(u8),80)"));
}

test "the initial value of a global is kept whether it is reported before or after its first use" {
    initTestAllocator();
    defer clr_allocator.deinit();

    const pointer_ip_idx = 100;
    const nav_idx = 5;
    const from_nav: clr.GlobalInfo = .{
        .ip_idx = undefined, // not known to updateNav
        .type_str = "from nav",
        .children = .{ .union_field = .{ .active_field_index = 1, .num_fields = 3, .field_value_ip_idx = null } },
    };

    for ([_]bool{ true, false }) |nav_first| {
        clr.resetGlobals();
        defer clr.resetGlobals();
        if (nav_first) clr.registerNavGlobal(nav_idx, from_nav);
        _ = clr.registerGlobalWithNav(pointer_ip_idx, nav_idx, "from function", null, .{ .scalar = {} });
        if (!nav_first) clr.registerNavGlobal(nav_idx, from_nav);
        clr.applyNavGlobals();

        try std.testing.expectEqual(1, clr.getGlobalsCount());
        var globals = clr.getGlobalsIterator();
        const global = globals.next().?;
        try std.testing.expectEqual(pointer_ip_idx, global.ip_idx);
        try std.testing.expectEqualStrings("from nav", global.type_str);
        try std.testing.expectEqual(1, global.children.union_field.active_field_index.?);
    }
}

test "parts of a global are linked to it whether or not the whole global is used" {
    initTestAllocator();
    defer deinitTestAllocator();

    const nav_idx = 5;
    const from_nav: clr.GlobalInfo = .{ .ip_idx = undefined, .type_str = ".{ .scalar = .{} }", .children = .{ .scalar = {} } };
    for ([_]bool{ true, false }) |uses_whole| {
        clr.resetGlobals();
        defer clr.resetGlobals();
        clr.registerNavGlobal(nav_idx, from_nav);
        // Not reported, because it is declared elsewhere
        clr.registerGlobalPart(203, .{ .nav_idx = nav_idx + 1, .path = &.{.{ .element = 1 }} });
        // The element is found first, e.g. in another function
        clr.registerGlobalPart(201, .{ .nav_idx = nav_idx, .path = &.{ .{ .field = 1 }, .{ .element = 3 } } });
        clr.registerGlobalPart(202, .{ .nav_idx = nav_idx, .path = &.{}, .slice = .{ .first = 1, .len = 2, .array_len = 5 } });
        if (uses_whole) {
            _ = clr.registerGlobalWithNav(100, nav_idx, "from function", null, .{ .scalar = {} });
            _ = clr.registerGlobalWithNav(101, nav_idx, "from function", null, .{ .scalar = {} }); // e.g. a const pointer
        }
        clr.applyNavGlobals();

        const root: u32 = if (uses_whole) 100 else clr.unusedGlobalId(nav_idx);
        const result = codegen.epilogue(123, ".{ .void = {} }", &.{});
        for ([_][]const u8{
            try std.fmt.allocPrint(std.testing.allocator, ".{{ .ip_idx = {d}, .ty = .{{ .scalar = .{{}} }}", .{root}),
            try std.fmt.allocPrint(std.testing.allocator, "    refinements.addGlobalPart({d}, 201, &.{{ .{{ .field = 1 }}, .{{ .element = 3 }} }});\n", .{root}),
            try std.fmt.allocPrint(std.testing.allocator, "    refinements.addGlobalSlice({d}, 202, &.{{  }}, 1, 2, 5);\n", .{root}),
        }) |expected| {
            defer std.testing.allocator.free(expected);
            try std.testing.expect(std.mem.indexOf(u8, result, expected) != null);
        }
        try std.testing.expect(std.mem.indexOf(u8, result, "203") == null);
        const alias = "    refinements.addGlobalPart(100, 101, &.{  });\n";
        try std.testing.expectEqual(uses_whole, std.mem.indexOf(u8, result, alias) != null);
    }
}

test "global pointers are linked to their first target if that is a tracked global" {
    initTestAllocator();
    defer deinitTestAllocator();

    const from_nav: clr.GlobalInfo = .{ .ip_idx = undefined, .type_str = ".{ .scalar = .{} }", .children = .{ .scalar = {} } };
    for ([_]bool{ true, false }) |pointer_first| {
        clr.resetGlobals();
        defer clr.resetGlobals();
        for ([_]u32{ 1, 2, 3, 4 }) |nav_idx| clr.registerNavGlobal(nav_idx, from_nav);
        if (pointer_first) _ = clr.registerGlobalWithNav(101, 1, "from function", null, .{ .scalar = {} });
        clr.registerGlobalPart(202, .{ .nav_idx = 2, .path = &.{.{ .element = 2 }} });
        clr.registerGlobalPart(203, .{ .nav_idx = 9, .path = &.{} }); // not reported, so not tracked
        if (!pointer_first) _ = clr.registerGlobalWithNav(101, 1, "from function", null, .{ .scalar = {} });
        clr.registerGlobalTarget(1, 202, false);
        clr.registerGlobalTarget(2, 203, false);
        // Two globals that point to each other would never end
        clr.registerGlobalPart(204, .{ .nav_idx = 4, .path = &.{} });
        clr.registerGlobalPart(205, .{ .nav_idx = 3, .path = &.{} });
        clr.registerGlobalTarget(3, 204, false);
        clr.registerGlobalTarget(4, 205, true);
        clr.applyNavGlobals();

        const result = codegen.epilogue(123, ".{ .void = {} }", &.{});
        const line = "    refinements.setGlobalTarget(101, 202, false);\n";
        const position = std.mem.indexOf(u8, result, line) orelse return error.NotLinked;
        try std.testing.expect(position > std.mem.lastIndexOf(u8, result, "addGlobalPart(").?);
        try std.testing.expect(std.mem.indexOf(u8, result, ", 203, ") == null);
        try std.testing.expectEqual(2, std.mem.count(u8, result, "setGlobalTarget("));
    }
}

test "pointers inside of globals are linked unless that makes a circle" {
    initTestAllocator();
    defer deinitTestAllocator();
    clr.resetGlobals();
    defer clr.resetGlobals();

    const from_nav: clr.GlobalInfo = .{ .ip_idx = undefined, .type_str = ".{ .scalar = .{} }", .children = .{ .scalar = {} } };
    for ([_]u32{ 1, 2, 3, 4, 5 }) |nav_idx| clr.registerNavGlobal(nav_idx, from_nav);
    for ([_]u32{ 1, 2, 3, 4 }) |nav_idx| clr.registerGlobalPart(200 + nav_idx, .{ .nav_idx = nav_idx, .path = &.{} });
    _ = clr.registerGlobalWithNav(101, 1, "from function", null, .{ .scalar = {} });
    _ = clr.registerGlobalWithNav(102, 2, "from function", null, .{ .scalar = {} });
    _ = clr.registerGlobalWithNav(103, 3, "from function", null, .{ .scalar = {} });
    _ = clr.registerGlobalWithNav(105, 5, "from function", null, .{ .scalar = {} });
    // 1 -> 4 and 1 -> 2 -> 3, and then 3 -> 1 closes a circle
    clr.registerNestedTarget(1, .{ .path = &.{.{ .field = 0 }}, .ip_idx = 204, .merge = false });
    clr.registerNestedTarget(1, .{ .path = &.{ .{ .field = 1 }, .{ .element = 2 } }, .ip_idx = 202, .merge = true });
    clr.registerNestedTarget(1, .{ .path = &.{.{ .field = 2 }}, .ip_idx = null, .merge = false });
    clr.registerGlobalTarget(2, 203, false);
    clr.registerNestedTarget(3, .{ .path = &.{.{ .field = 0 }}, .ip_idx = 201, .merge = false });
    clr.registerNestedTarget(3, .{ .path = &.{.{ .field = 1 }}, .ip_idx = 204, .merge = false });
    // Only refers to a constant
    clr.registerNestedTarget(5, .{ .path = &.{.{ .field = 0 }}, .ip_idx = null, .merge = false });
    clr.applyNavGlobals();

    const result = codegen.epilogue(123, ".{ .void = {} }", &.{});
    const first = "    refinements.setNestedTargets(101, &.{ .{ .path = &.{ .{ .field = 0 } }, .target = 204 }, .{ .path = &.{ .{ .field = 1 }, .{ .element = 2 } }, .target = 202, .merge = true }, .{ .path = &.{ .{ .field = 2 } }, .target = null } });\n";
    const position = std.mem.indexOf(u8, result, first) orelse return error.NotLinked;
    try std.testing.expect(position > std.mem.lastIndexOf(u8, result, "addGlobalPart(").?);
    const third = "    refinements.setNestedTargets(103, &.{ .{ .path = &.{ .{ .field = 0 } }, .target = null }, .{ .path = &.{ .{ .field = 1 } }, .target = 204 } });\n";
    try std.testing.expect(std.mem.indexOf(u8, result, third) != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "refinements.setGlobalTarget(102, 203, false);") != null);
    try std.testing.expectEqual(2, std.mem.count(u8, result, "setNestedTargets("));
}

test "optionals inside of globals start as null or with a value" {
    initTestAllocator();
    defer deinitTestAllocator();
    clr.resetGlobals();
    defer clr.resetGlobals();

    const from_nav: clr.GlobalInfo = .{ .ip_idx = undefined, .type_str = ".{ .scalar = .{} }", .loc = .{ .file = "app.zig", .line = 3, .column = 1 }, .children = .{ .scalar = {} } };
    for ([_]u32{ 1, 2, 3 }) |nav_idx| clr.registerNavGlobal(nav_idx, from_nav);
    clr.registerGlobalPart(202, .{ .nav_idx = 2, .path = &.{.{ .field = 1 }} });
    _ = clr.registerGlobalWithNav(101, 1, "from function", null, .{ .scalar = {} });
    clr.registerNestedOptional(1, .{ .path = &.{.{ .field = 0 }}, .is_null = true });
    clr.registerNestedOptional(1, .{ .path = &.{ .{ .field = 1 }, .{ .element = 2 } }, .depth = 1, .is_null = false });
    clr.registerNestedOptional(2, .{ .path = &.{.{ .field = 0 }}, .is_null = true });
    clr.registerNestedOptional(3, .{ .path = &.{.{ .field = 0 }}, .is_null = true }); // no function can reach it
    clr.registerNestedTarget(1, .{ .path = &.{.{ .field = 2 }}, .ip_idx = 202, .merge = true });
    clr.applyNavGlobals();

    const result = codegen.epilogue(123, ".{ .void = {} }", &.{});
    const first = "    refinements.setNestedOptionals(101, .{ .file = \"app.zig\", .line = 3, .column = 1 }, &.{ .{ .path = &.{ .{ .field = 0 } }, .is_null = true }, .{ .path = &.{ .{ .field = 1 }, .{ .element = 2 } }, .depth = 1, .is_null = false } });\n";
    const position = std.mem.indexOf(u8, result, first) orelse return error.NotEmitted;
    // Merging the elements of an array needs their states
    try std.testing.expect(position < std.mem.indexOf(u8, result, "setNestedTargets(").?);
    // A global that is only used in parts, and has no pointers that are linked
    var buf: [100]u8 = undefined;
    const second = try std.fmt.bufPrint(&buf, "    refinements.setNestedOptionals({d}, .{{ .file = ", .{clr.unusedGlobalId(2)});
    try std.testing.expect(std.mem.indexOf(u8, result, second) != null);
    try std.testing.expectEqual(2, std.mem.count(u8, result, "setNestedOptionals("));
}

test "only whole names of descriptor functions are intercepted" {
    for ([_][]const u8{ "Io.File.close", "Io.Dir.openFile", "os.linux.close", "os.linux.errno__func_1234", "posix.openat" }) |fqn| {
        try std.testing.expect(codegen.shouldIntercept(fqn));
    }
    for ([_][]const u8{ "Io.File.closeMany", "Io.Dir.openFileAbsolute", "Io.File.stat", "os.linux.close_range", "posix.readlink", "app.os.linux.close" }) |fqn| {
        try std.testing.expect(!codegen.shouldIntercept(fqn));
    }
}

test "try_ptr is emitted with the pointer from its payload, not its type" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const ptr_ref = @as(Air.Inst.Index, @enumFromInt(5)).toRef();
    const extra: []const u32 = &.{ 0, @intFromEnum(ptr_ref), 0 };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, extra, &.{});
    const datum: Data = .{ .ty_pl = .{ .ty = no_type, .payload = 1 } };
    const result = codegen._instLine(&info, .try_ptr, datum, 6, null);
    try std.testing.expectEqualStrings("    try Inst.apply(state, 6, .{ .try_ptr = .{ .src = .{ .inst = 5 } } });\n", result);
}

test "the body of a block runs before what follows the block, whatever its indices are" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // The compiler expands safe casts in place, and appends the instructions of the expansion:
    // %0 = block({ %3 = dbg_stmt; %4 = br %0 }); %1 = dbg_stmt; %2 = ret_safe
    const tags: []const Tag = &.{ .block, .dbg_stmt, .ret_safe, .dbg_stmt, .br };
    const data: []const Data = &.{
        .{ .ty_pl = .{ .ty = no_type, .payload = 5 } },
        .{ .dbg_stmt = .{ .line = 1, .column = 1 } },
        .{ .un_op = @as(Air.Inst.Index, @enumFromInt(0)).toRef() },
        .{ .dbg_stmt = .{ .line = 3, .column = 3 } },
        .{ .br = .{ .block_inst = @enumFromInt(0), .operand = @as(Air.Inst.Index, @enumFromInt(3)).toRef() } },
    };
    const extra: []const u32 = &.{ 1, 3, 0, 1, 2, 2, 3, 4 };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, tags, data, extra, &.{});
    const result = codegen.generateFunction(42, "test.main", &info, 10, "test.zig");

    var pos: usize = 0;
    for ([_][]const u8{ "(state, 0, .{ .block", "(state, 3, .{ .dbg_stmt", "(state, 4, .{ .br", "(state, 1, .{ .dbg_stmt", "(state, 2, .{ .ret_safe" }) |line| {
        pos = std.mem.indexOfPos(u8, result, pos, line) orelse {
            std.debug.print("{s} is missing or too early in:\n{s}\n", .{ line, result });
            return error.WrongOrder;
        };
    }
}

/// Generates `outer: { [earlier_break: if (c) break :outer;] const v = optional orelse <otherwise>; dbg }; dbg`
/// where `.br` stands for `break :outer`
fn nullCheckLines(arena: std.mem.Allocator, earlier_break: bool, otherwise: Tag) []const u8 {
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    const at = struct {
        fn ref(i: u32) Air.Inst.Ref {
            return @as(Air.Inst.Index, @enumFromInt(i)).toRef();
        }
        fn br(block: u32) Data {
            return .{ .br = .{ .block_inst = @enumFromInt(block), .operand = ref(0) } };
        }
    };
    const tags: []const Tag = &.{ .dbg_stmt, .block, .block, .is_non_null, .cond_br, .br, otherwise, .dbg_stmt, .dbg_stmt, .ret_safe, .block, .cond_br, .br, .br };
    const stmt: Data = .{ .dbg_stmt = .{ .line = 1, .column = 1 } };
    const data: []const Data = &.{
        stmt,
        .{ .ty_pl = .{ .ty = no_type, .payload = if (earlier_break) 6 else 7 } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 11 } },
        .{ .un_op = at.ref(0) },
        .{ .pl_op = .{ .operand = at.ref(3), .payload = 14 } },
        at.br(2),
        if (otherwise == .br) at.br(1) else .{ .un_op = at.ref(0) },
        stmt,
        stmt,
        .{ .un_op = at.ref(0) },
        .{ .ty_pl = .{ .ty = no_type, .payload = 19 } },
        .{ .pl_op = .{ .operand = at.ref(0), .payload = 21 } },
        at.br(1),
        at.br(10),
    };
    const extra: []const u32 = if (earlier_break)
        &.{ 1, 4, 0, 1, 8, 9, 3, 10, 2, 7, 0, 2, 3, 4, 1, 1, 0, 5, 6, 1, 11, 1, 1, 0, 12, 13 }
    else
        &.{ 1, 4, 0, 1, 8, 9, 0, 2, 2, 7, 0, 2, 3, 4, 1, 1, 0, 5, 6, 1, 11, 1, 1, 0, 12, 13 };
    const info = testFnInfo(arena, &name_map, &empty_field_map, tags, data, extra, &.{});
    return codegen.generateFunction(42, "test.main", &info, 10, "test.zig");
}

test "a null check that returns or exits the program skips the rest of the function" {
    initTestAllocator();
    defer deinitTestAllocator();
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    // A call that doesn't return is followed by `.unreach`
    for ([_]Tag{ .ret_safe, .unreach }) |otherwise| {
        const result = nullCheckLines(arena.allocator(), false, otherwise);
        try expectInOrder(result, &.{ "    end: {\n", "if (try Inst.null_check_br(state, 4, fn_42_cond_br_true_4, fn_42_cond_br_false_4) != null) break :end;\n", "(state, 7, .{ .dbg_stmt", "(state, 8, .{ .dbg_stmt", "(state, 9, .{ .ret_safe", "    }\n    try Inst.mergeEarlyReturns(state);\n" });
    }
}

test "a function that can end the program tells whether it returned" {
    initTestAllocator();
    defer deinitTestAllocator();
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    const exits = nullCheckLines(arena.allocator(), false, .unreach);
    try expectInOrder(exits, &.{ "    refinements.testValid(base_gid);\n", "    return Inst.returnedGid(state);\n}\n" });
    // Nothing else than returning, or a return that isn't recorded
    for ([_]Tag{ .ret_safe, .ret }) |otherwise| {
        const returns = nullCheckLines(arena.allocator(), false, otherwise);
        try expectInOrder(returns, &.{ "    refinements.testValid(base_gid);\n", "    return return_gid;\n}\n" });
    }
    try std.testing.expect(!codegen._canEndProgram(&.{ .call, .@"try", .unreach }));
    try std.testing.expect(!codegen._canEndProgram(&.{ .ret, .unreach }));
    try std.testing.expect(codegen._canEndProgram(&.{ .ret_safe, .unreach }));
    try std.testing.expect(codegen._canEndProgram(&.{ .call, .ret_safe }));
}

test "a null check only skips the rest of a block that something breaks from" {
    initTestAllocator();
    defer deinitTestAllocator();
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    // The branch for null breaks from it, or an earlier branch does
    for ([_]Tag{ .br, .ret_safe, .unreach }) |otherwise| {
        const result = nullCheckLines(arena.allocator(), otherwise != .br, otherwise);
        try expectInOrder(result, &.{ "(state, 1, .{ .block", "    end_1: {\n", "(state, 4, fn_42_cond_br_true_4, fn_42_cond_br_false_4) != null) break :end_1;\n", "(state, 7, .{ .dbg_stmt", "    }\n", "(state, 8, .{ .dbg_stmt", "(state, 9, .{ .ret_safe" });
    }
}

test "a pointer to a length is only loaded, whatever is in memory that was never set" {
    initTestAllocator();
    defer deinitTestAllocator();
    var arena = clr_allocator.newArena();
    defer arena.deinit();
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    const slice = @as(Air.Inst.Index, @enumFromInt(0)).toRef();
    const pointer = @as(Air.Inst.Index, @enumFromInt(1)).toRef();
    const tags: []const Tag = &.{ .dbg_stmt, .ptr_slice_len_ptr, .dbg_empty_stmt, .ret_safe };
    var data = [_]Data{
        .{ .dbg_stmt = .{ .line = 1, .column = 1 } },
        .{ .ty_op = .{ .ty = no_type, .operand = slice } },
        .{ .no_op = {} },
        .{ .un_op = slice },
    };
    const words: *[@sizeOf(Data) / 4]u32 = @ptrCast(@alignCast(&data[2]));
    @memset(words[0..2], @intFromEnum(pointer));
    const extra: []const u32 = &.{ 1, 4, 0, 1, 2, 3 };
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, tags, &data, extra, &.{});
    const loaded = codegen.generateFunction(42, "test.main", &info, 10, "test.zig");
    try std.testing.expect(std.mem.indexOf(u8, loaded, "forgetSliceLength") == null);

    data[3] = .{ .un_op = pointer };
    const returned = codegen.generateFunction(42, "test.main", &info, 10, "test.zig");
    try expectInOrder(returned, &.{"Inst.forgetSliceLength(state, "});
}

/// Generates `block: { if (c) { <may exit>; break :block; } else <otherwise>; }; dbg; return`
fn endingBranchLines(arena: std.mem.Allocator, condition: Tag, otherwise: Tag) []const u8 {
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    const zero = @as(Air.Inst.Index, @enumFromInt(0)).toRef();
    const br: Data = .{ .br = .{ .block_inst = @enumFromInt(1), .operand = zero } };
    const stmt: Data = .{ .dbg_stmt = .{ .line = 1, .column = 1 } };
    const tags: []const Tag = &.{ condition, .block, .cond_br, .unreach, .br, otherwise, .dbg_stmt, .ret_safe };
    const data: []const Data = &.{
        if (condition == .dbg_stmt) stmt else .{ .un_op = zero },
        .{ .ty_pl = .{ .ty = no_type, .payload = 6 } },
        .{ .pl_op = .{ .operand = zero, .payload = 8 } },
        .{ .no_op = {} },
        br,
        if (otherwise == .br) br else .{ .un_op = zero },
        stmt,
        .{ .un_op = zero },
    };
    const extra: []const u32 = &.{ 1, 4, 0, 1, 6, 7, 1, 2, 2, 1, 0, 3, 4, 5 };
    const info = testFnInfo(arena, &name_map, &empty_field_map, tags, data, extra, &.{});
    return codegen.generateFunction(42, "test.main", &info, 10, "test.zig");
}

test "branches that can all end skip the rest of the function" {
    initTestAllocator();
    defer deinitTestAllocator();
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    const ending = endingBranchLines(arena.allocator(), .dbg_stmt, .ret_safe);
    try expectInOrder(ending, &.{ "    end: {\n", "    if (try Inst.ending_cond_br(state, 2, fn_42_cond_br_true_2, fn_42_cond_br_false_2, .{ .may_end, .ends }) != null) break :end;\n", "(state, 6, .{ .dbg_stmt", "(state, 7, .{ .ret_safe", "    }\n    try Inst.mergeEarlyReturns(state);\n" });

    // The other branch goes on right after the block
    const going_on = endingBranchLines(arena.allocator(), .dbg_stmt, .br);
    try expectInOrder(going_on, &.{"    try Inst.cond_br(state, 2, fn_42_cond_br_true_2, fn_42_cond_br_false_2);\n"});
    // The same if only the branch with a value can end
    const for_value = endingBranchLines(arena.allocator(), .is_non_null, .br);
    try expectInOrder(for_value, &.{"    _ = try Inst.null_check_br(state, 2, fn_42_cond_br_true_2, fn_42_cond_br_false_2);\n"});
}

fn expectInOrder(result: []const u8, lines: []const []const u8) !void {
    var pos: usize = 0;
    for (lines) |line| {
        pos = std.mem.indexOfPos(u8, result, pos, line) orelse {
            std.debug.print("{s} is missing or too early in:\n{s}\n", .{ line, result });
            return error.WrongOrder;
        };
    }
}

test "aggregate elements are emitted for more than five fields" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();
    var name_map = std.AutoHashMapUnmanaged(u32, []const u8).empty;

    var extra: [7]u32 = undefined;
    for (&extra, 0..) |*slot, i| {
        const inst: Air.Inst.Index = @enumFromInt(i);
        slot.* = @intFromEnum(inst.toRef());
    }
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &extra, &.{});

    // The elements start at index 1 of extra
    try std.testing.expectEqualStrings(
        ".{ .inst = 1 }, .{ .inst = 2 }, .{ .inst = 3 }, .{ .inst = 4 }, .{ .inst = 5 }, .{ .inst = 6 }",
        codegen._aggregateElements(&info, 1, 6),
    );
    try std.testing.expectEqualStrings("", codegen._aggregateElements(&info, 1, 0));
}

test "a region of short arrays is one element without separate inner elements" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();
    const pointer = ".{ .pointer = .{ .to = &.{ .scalar = .{} } } }";
    const expected = ".{ .pointer = .{ .to = &.{ .scalar = .{} }, .multiplicity = .region } }";

    try std.testing.expectEqualStrings(expected, codegen.typeStringWithRegionMultiplicity(arena.allocator(), pointer));
    const array = ".{ .array = .{ .len = 2, .to = &" ++ pointer ++ " } }";
    try std.testing.expectEqualStrings(expected, codegen.typeStringWithRegionMultiplicity(arena.allocator(), array));
    const nested = ".{ .array = .{ .len = 3, .to = &" ++ array ++ " } }";
    try std.testing.expectEqualStrings(expected, codegen.typeStringWithRegionMultiplicity(arena.allocator(), nested));
}

test "only integers and booleans have a value" {
    try std.testing.expectEqual(1, codegen.intValue(dummy_ip, .one_u8));
    try std.testing.expectEqual(-1, codegen.intValue(dummy_ip, .negative_one));
    try std.testing.expectEqual(1, codegen.intValue(dummy_ip, .bool_true));
    try std.testing.expectEqual(0, codegen.intValue(dummy_ip, .bool_false));
    try std.testing.expectEqual(null, codegen.intValue(dummy_ip, .void_value));
    try std.testing.expectEqual(null, codegen.intValue(dummy_ip, .undef));
}

test "only operations with the mathematical result are exact" {
    const datum: Data = .{ .bin_op = .{ .lhs = instRef(1), .rhs = instRef(2) } };
    const operands = ".lhs = .{ .inst = 1 }, .rhs = .{ .inst = 2 }";
    try expectInstLine(.add_safe, datum, &.{}, "    try Inst.apply(state, 0, .{ .add = .{ " ++ operands ++ ", .is_exact = true } });\n");
    try expectInstLine(.add_wrap, datum, &.{}, "    try Inst.apply(state, 0, .{ .add = .{ " ++ operands ++ " } });\n");
    try expectInstLine(.sub_sat, datum, &.{}, "    try Inst.apply(state, 0, .{ .sub = .{ " ++ operands ++ " } });\n");
}

test "not tells whether it negates a boolean" {
    try expectInstLine(.not, .{ .ty_op = .{ .ty = .fromInterned(.bool_type), .operand = instRef(1) } }, &.{}, "    try Inst.apply(state, 0, .{ .not = .{ .src = .{ .inst = 1 }, .is_bool = true } });\n");
    try expectInstLine(.not, .{ .ty_op = .{ .ty = .fromInterned(.u8_type), .operand = instRef(1) } }, &.{}, "    try Inst.apply(state, 0, .{ .not = .{ .src = .{ .inst = 1 } } });\n");
}

test "elements of an aggregate have the value of a constant" {
    initTestAllocator();
    defer deinitTestAllocator();

    var arena = clr_allocator.newArena();
    defer arena.deinit();
    var name_map = std.AutoHashMapUnmanaged(u32, []const u8).empty;

    const extra = [_]u32{@intFromEnum(Air.Inst.Ref.bool_true)};
    const info = testFnInfo(arena.allocator(), &name_map, &empty_field_map, &.{}, &.{}, &extra, &.{});
    const elements = codegen._aggregateElements(&info, 0, 1);
    try std.testing.expect(std.mem.endsWith(u8, elements, ".ty = .{ .scalar = .{} }, .value = 1 } }"));
}

fn expectContains(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) == null) {
        std.debug.print("expected to find\n{s}\nin\n{s}\n", .{ part, text });
        return error.TestExpectedContains;
    }
}

test "types that are only named are found in generated code" {
    initTestAllocator();
    var types: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    codegen.addNamedTypes(&types, ".{ .pointer = .{ .to = &.{ .recursive = 41 } } }, .{ .recursive = 7 }, .{ .recursive = 41 }");
    codegen.addNamedTypes(&types, ".{ .scalar = .{} }");
    try std.testing.expectEqualSlices(u32, &.{ 41, 7 }, types.keys());
}

test "a program with exported functions gets a table of them" {
    initTestAllocator();
    clr.resetGlobals();
    defer clr.resetGlobals();
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    var field_map: clr.FieldHashMap = .empty;
    const functions = [_]clr.ExportedFunction{
        .{ .func_index = 5, .name = "a.first", .file = "a.zig", .line = 3, .return_type = ".{ .void = {} }", .param_types = &.{} },
        .{ .func_index = 8, .name = "a.second", .file = "a.zig", .line = 9, .return_type = ".{ .scalar = .{} }", .param_types = &.{ ".{ .scalar = .{} }", ".{ .void = {} }" } },
    };
    const library = codegen.emitExported(&functions, &.{}, false, &.{""}, &name_map, &field_map, dummy_ip);
    try expectContains(library, ".{ .name = \"a.first\", .file = \"a.zig\", .line = 3, .run = &fn_5, .param_types = &.{}, .return_type = .{ .void = {} } },");
    try expectContains(library, ".run = &fn_8, .param_types = &.{.{ .scalar = .{} }, .{ .void = {} }}, .return_type = .{ .scalar = .{} } },");
    try expectContains(library, ".main = null,");

    const with_main = codegen.emitExported(&functions, &.{}, true, &.{""}, &name_map, &field_map, dummy_ip);
    try expectContains(with_main, ".main = &runMain,");
    try expectContains(codegen.epilogueExported(1, ".{ .void = {} }", &.{}), "fn runMain");
    try std.testing.expect(std.mem.indexOf(u8, codegen.epilogueExported(null, null, &.{}), "fn runMain") == null);
}

test "functions that only an exported function calls are kept" {
    initTestAllocator();
    const Mir = clr.FuncMir;
    const main: Mir = .{ .func_index = 1, .owner_nav = 1, .text = "", .call_targets = &.{}, .name_mappings = &.{}, .field_mappings = &.{} };
    const exported: Mir = .{ .func_index = 2, .owner_nav = 2, .text = "", .call_targets = &.{.{ .index = 3, .arity = 0 }}, .name_mappings = &.{}, .field_mappings = &.{} };
    const called: Mir = .{ .func_index = 3, .owner_nav = 3, .text = "", .call_targets = &.{}, .name_mappings = &.{}, .field_mappings = &.{} };
    const unused: Mir = .{ .func_index = 4, .owner_nav = 4, .text = "", .call_targets = &.{}, .name_mappings = &.{}, .field_mappings = &.{} };
    var list = [_]*const Mir{ &main, &exported, &called, &unused };
    const reachable = @import("tree_shaker.zig").shake(&list, &.{ 1, 2 });
    try std.testing.expectEqual(3, reachable.count());
    try std.testing.expect(reachable.contains(3) and !reachable.contains(4));
}

test "fields of a constant that are all the same have the same value" {
    const value: InternPool.Index = .bool_true;
    const repeated: InternPool.Key.Aggregate = .{ .ty = .void_type, .storage = .{ .repeated_elem = value } };
    try std.testing.expectEqual(value, codegen._aggregateElement(repeated, 0).?);
    try std.testing.expectEqual(value, codegen._aggregateElement(repeated, 1).?);

    const separate: InternPool.Key.Aggregate = .{ .ty = .void_type, .storage = .{ .elems = &.{ .bool_false, value } } };
    try std.testing.expectEqual(value, codegen._aggregateElement(separate, 1).?);
    try std.testing.expectEqual(null, codegen._aggregateElement(separate, 2));
}
