const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Context = @import("../Context.zig");
const core = @import("../core.zig");
const State = @import("../lib.zig").State;
const tag = @import("../tag.zig");
const Gid = Refinements.Gid;
const MemorySafety = @import("memory_safety.zig").MemorySafety;

var test_buf: [4096]u8 = undefined;
var test_discarding = std.Io.Writer.Discarding.init(&test_buf);

fn initTest() struct { Context, Refinements } {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator, &test_discarding.writer);
    ctx.push_fn("test_func") catch @panic("out of memory initializing test trace");
    return .{ ctx, Refinements.init(allocator) };
}

fn testState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
        .restrict = .memory_safety,
    };
}

fn makeRegion(refinements: *Refinements, gid: Gid) Gid {
    refinements.at(gid).setMultiplicity(.region);
    return gid;
}

fn shouldNotExecuteProcessArgsOverride(_: *Context, _: *Refinements, _: Gid, _: []const Gid) anyerror!Gid {
    return error.ProcessArgsOverrideDidNotIntercept;
}

test "alloc sets stack metadata on pointee" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc creates a stack pointer
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    // Check pointer has stack metadata
    const ptr_gid = results[0].refinement.?;
    const ms = refinements.at(ptr_gid).pointer.analyte.memory_safety.?;
    try std.testing.expect(ms == .stack);
    try std.testing.expectEqual(@as(usize, 1), ms.stack.trace.len());
    try std.testing.expectEqualStrings("test_func", Context.traceLeaf(ms.stack.trace).?.function);
}

test "undefined region type initializes placeholder memory_safety recursively" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const ref = try tag.typeToRefinement(.{ .undefined = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } }, &refinements);
    const region_gid = try refinements.appendEntity(ref);
    const elem_gid = region_gid;

    try std.testing.expectEqual(.placeholder, std.meta.activeTag(refinements.at(region_gid).scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(refinements.at(elem_gid).scalar.analyte.memory_safety.?));
}

test "set_union_tag initializes pointer field targets as placeholders" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const union_type = tag.Type{ .@"union" = &.{
        .type_id = 100,
        .variants = &.{
            .{ .scalar = .{} },
            .{ .pointer = .{ .to = &.{ .@"union" = &.{
                .type_id = 100,
                .variants = &.{
                    .{ .scalar = .{} },
                    .{ .pointer = .{ .to = &.{ .recursive = 100 } } },
                },
            } } } },
        },
    } };

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = union_type } });
    try Inst.apply(state, 1, .{ .set_union_tag = .{
        .ptr = .{ .inst = 0 },
        .field_index = 1,
        .ty = union_type.@"union".variants[1],
    } });
    try Inst.apply(state, 2, .{ .struct_field_ptr = .{
        .base = .{ .inst = 0 },
        .field_index = 1,
        .ty = .{ .pointer = .{ .to = &union_type.@"union".variants[1] } },
        .type_id = 100,
    } });

    const ptr_gid = results[2].refinement.?;
    const field_gid = refinements.at(ptr_gid).pointer.info.to;
    const nested_union_gid = refinements.at(field_gid).pointer.info.to;
    try std.testing.expect(refinements.at(nested_union_gid).@"union".analyte.memory_safety != null);
}

test "init_global initializes undefined pointer field targets as placeholders" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const target_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const ptr_field_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .placeholder = {} } }, .info = .{
        .to = target_gid,
    } } });
    const fields = try ctx.allocator.dupe(Gid, &.{ptr_field_gid});
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 200,
    } });
    const global_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = struct_gid } } });

    MemorySafety.init_global(&refinements, global_ptr_gid, struct_gid, &ctx, false, false, .{ .file = "test.zig", .line = 1, .column = 1 }, null);

    try std.testing.expect(refinements.at(target_gid).scalar.analyte.memory_safety != null);
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(refinements.at(target_gid).scalar.analyte.memory_safety.?));
}

test "hashmap_header inherits memory safety from metadata pointer" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocation: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .root_gid = null, .allocator_gid = 1, .type_id = 0 } };
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = allocation },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const metadata_payload_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = allocation }, .info = .{
        .to = region_gid,
    } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{
        .to = metadata_payload_gid,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const size_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = metadata_gid;
    fields[1] = size_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 100,
        .fields = fields,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = struct_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .hashmap_header = .{
        .self = .{ .inst = 0 },
        .ty = .{ .pointer = .{ .to = &.{ .@"struct" = &.{ .type_id = 101, .fields = &.{.{ .scalar = .{} }} } } } },
    } });

    const result_gid = results[1].refinement.?;
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(result_gid).pointer.analyte.memory_safety.?));
    const pointee_gid = refinements.at(result_gid).pointer.info.to;
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(pointee_gid).@"struct".analyte.memory_safety.?));
}

test "hashmap_header rejects placeholder metadata provenance" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .placeholder = {} } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const metadata_payload_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .placeholder = {} } }, .info = .{
        .to = region_gid,
    } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{ .to = metadata_payload_gid } });
    const size_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = metadata_gid;
    fields[1] = size_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 100,
        .fields = fields,
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = struct_gid;
    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 1, .{ .hashmap_header = .{
        .self = .{ .inst = 0 },
        .ty = .{ .pointer = .{ .to = &.{ .@"struct" = &.{ .type_id = 101, .fields = &.{.{ .scalar = .{} }} } } } },
    } });
    try std.testing.expectError(error.HashMapStorageProvenanceMissing, result);
}

test "array_elem_val from region value copies element memory safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    results[0].refinement = region_gid;

    try Inst.apply(state, 1, .{ .array_elem_val = .{ .base = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(result_gid).scalar.analyte.memory_safety.?));
}

test "struct_field_ptr through reinterpreted region inherits base pointer memory" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .placeholder = {} } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = region_gid } } }, .info = .{
        .to = region_gid,
    } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .struct_field_ptr = .{
        .base = .{ .inst = 0 },
        .field_index = 0,
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
        .type_id = 123,
    } });

    const field_ptr_gid = results[1].refinement.?;
    const field_ptr_ms = refinements.at(field_ptr_gid).pointer.analyte.memory_safety.?;
    try std.testing.expectEqual(.stack, std.meta.activeTag(field_ptr_ms));

    const field_gid = refinements.at(field_ptr_gid).pointer.info.to;
    const field_ms = refinements.at(field_gid).scalar.analyte.memory_safety.?;
    try std.testing.expectEqual(.stack, std.meta.activeTag(field_ms));
}

test "struct_field_ptr through reinterpreted region initializes pointer field target" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .placeholder = {} } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = region_gid } } }, .info = .{
        .to = region_gid,
    } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .struct_field_ptr = .{
        .base = .{ .inst = 0 },
        .field_index = 0,
        .ty = .{ .pointer = .{ .to = &.{
            .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } },
        } } },
        .type_id = 123,
    } });

    const field_ptr_gid = results[1].refinement.?;
    const field_gid = refinements.at(field_ptr_gid).pointer.info.to;
    const nested_region_gid = refinements.at(field_gid).pointer.info.to;
    const nested_elem_gid = nested_region_gid;

    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(field_gid).pointer.analyte.memory_safety.?));
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(refinements.at(nested_region_gid).scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(refinements.at(nested_elem_gid).scalar.analyte.memory_safety.?));
}

test "bitcast initializes missing children under initialized pointer target" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const field_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const target_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = try refinements.list.allocator.dupe(Gid, &.{field_gid}),
        .type_id = 123,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = target_gid,
    } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .bitcast = .{
        .src = .{ .inst = 0 },
        .ty = .{ .pointer = .{ .to = &.{ .@"struct" = &.{ .type_id = 123, .fields = &.{.{ .scalar = .{} }} } } } },
    } });

    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(field_gid).scalar.analyte.memory_safety.?));
}

test "call intercepts mem.Allocator.create and sets allocation metadata" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create allocator refinement (the allocator argument)
    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = alloc_gid; // allocator at inst 0

    const state = testState(&ctx, &results, &refinements);

    // Call mem.Allocator.create - Inst.call creates the return structure
    const scalar_type: tag.Type = .{ .scalar = .{} };
    const ptr_type: tag.Type = .{ .pointer = .{ .to = &scalar_type } };
    const return_type: tag.Type = .{ .errorunion = .{ .to = &ptr_type } };
    const args = &[_]tag.Src{.{ .inst = 0 }}; // allocator arg
    try Inst.call(state, 1, null, return_type, args, "std.mem.Allocator.create");

    // Check the result was created and POINTEE has allocation metadata
    // Note: memory_safety is set on the POINTEE, not the pointer itself.
    // The pointer is a return value (register/stack), the pointee is on the heap.
    const eu_gid = results[1].refinement.?;
    const ptr_gid = refinements.at(eu_gid).errorunion.to;
    const pointee_gid = refinements.at(ptr_gid).pointer.info.to;
    const ms = refinements.at(pointee_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .allocated);
}

test "call intercepts mem.Allocator.destroy and marks allocation freed" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create allocator refinement
    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create pointee (scalar) with allocation metadata - destroy checks pointee's memory_safety
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid; // allocator at inst 0
    results[1].refinement = ptr_gid; // pointer at inst 1

    const state = testState(&ctx, &results, &refinements);

    // Call mem.Allocator.destroy
    const args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } }; // allocator, ptr
    try Inst.call(state, 2, null, .{ .void = {} }, args, "std.mem.Allocator.destroy");

    // Check the pointee is marked as freed
    const ms = refinements.at(scalar_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .allocated);
    try std.testing.expect(ms.allocated.freed != null);
}

test "call intercepts HashMap Metadata mutator" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const return_gid = try refinements.appendEntity(.{ .void = {} });
    results[0].refinement = return_gid;

    const intercepted = try MemorySafety.call(
        state,
        0,
        .{ .void = {} },
        &.{},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).Metadata.fill",
    );

    try std.testing.expect(intercepted);
}

test "call intercepts HashMap keys accessor with metadata-backed pointer view" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const metadata_region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const metadata_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = metadata_region_gid,
        .allocator_gid = alloc_gid,
        .type_id = 100,
    } } }, .info = .{
        .to = metadata_region_gid,
    } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{ .to = metadata_ptr_gid } });
    const size_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = metadata_gid;
    fields[1] = size_gid;
    const self_gid = try refinements.appendEntity(.{ .@"struct" = .{ .type_id = 200, .fields = fields } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = self_gid;
    const state = testState(&ctx, &results, &refinements);

    const result_region_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    const result_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = result_region_gid } } });
    results[1].refinement = result_gid;

    const intercepted = try MemorySafety.call(
        state,
        1,
        .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        &.{.{ .inst = 0 }},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).keys",
    );

    try std.testing.expect(intercepted);
    const result_ref = refinements.at(result_gid);
    try std.testing.expect(result_ref.pointer.analyte.memory_safety != null);
    const pointee_ms = refinements.at(result_ref.pointer.info.to).scalar.analyte.memory_safety.?;
    try std.testing.expect(pointee_ms != .placeholder);

    const iterator_len_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const iterator_metadata_region_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    const iterator_metadata_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = iterator_metadata_region_gid } } });
    const iterator_values_region_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    const iterator_values_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = iterator_values_region_gid } } });
    const iterator_fields = try std.testing.allocator.alloc(Gid, 3);
    iterator_fields[0] = iterator_len_gid;
    iterator_fields[1] = iterator_metadata_gid;
    iterator_fields[2] = iterator_values_gid;
    const iterator_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 300,
        .fields = iterator_fields,
    } });
    results[1].refinement = iterator_gid;

    const iterator_intercepted = try MemorySafety.call(
        state,
        1,
        .{ .@"struct" = &.{ .type_id = 300, .fields = &.{} } },
        &.{.{ .inst = 0 }},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).valueIterator",
    );

    try std.testing.expect(iterator_intercepted);
    try std.testing.expect(refinements.at(iterator_metadata_gid).pointer.analyte.memory_safety.? != .placeholder);
    try std.testing.expect(refinements.at(iterator_values_gid).pointer.analyte.memory_safety.? != .placeholder);
}

test "call intercepts HashMap capacity-assume mutator" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const return_gid = try refinements.appendEntity(.{ .void = {} });
    results[0].refinement = return_gid;

    const intercepted = try MemorySafety.call(
        state,
        0,
        .{ .void = {} },
        &.{},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).putAssumeCapacityNoClobberContext",
    );

    try std.testing.expect(intercepted);
}

test "call intercepts public HashMap put" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    results[0].refinement = try refinements.appendEntity(.{ .void = {} });

    const intercepted = try MemorySafety.call(
        state,
        0,
        .{ .void = {} },
        &.{},
        "hash_map.HashMap(u32,u32,hash_map.AutoContext(u32),80).put",
    );

    try std.testing.expect(intercepted);
}

test "privileged HashMap iterator preserves map and entry slot identity" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const map_gid = try refinements.appendEntity(try tag.typeToRefinement(
        .{ .hashmap = .{ .type_id = 200 } },
        &refinements,
    ));
    tag.splatInitCallReturnSlot(&refinements, map_gid, &ctx);
    refinements.at(map_gid).hashmap.allocator_gid = allocator_gid;
    const metadata_gid = refinements.at(map_gid).hashmap.metadata_gid;
    const key_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const value_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const entries = try refinements.list.allocator.alloc(Refinements.Refinement.HashMapRef.Entry, 1);
    entries[0] = .{ .key = key_gid, .value = value_gid };
    refinements.list.allocator.free(refinements.at(map_gid).hashmap.entries);
    refinements.at(map_gid).hashmap.entries = entries;
    refinements.at(map_gid).hashmap.analyte.memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = metadata_gid,
        .allocator_gid = allocator_gid,
        .type_id = 100,
    } };

    const iterator_type: tag.Type = .{ .@"struct" = &.{
        .type_id = 201,
        .fields = &.{ .{ .pointer = .{ .to = &.{ .hashmap = .{ .type_id = 200 } } } }, .{ .scalar = .{} } },
    } };
    const iterator_gid = try refinements.appendEntity(try tag.typeToRefinement(iterator_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, iterator_gid, &ctx);
    const entry_type: tag.Type = .{ .optional = .{ .to = &.{ .@"struct" = &.{
        .type_id = 202,
        .fields = &.{
            .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
            .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
        },
    } } } };
    const entry_gid = try refinements.appendEntity(try tag.typeToRefinement(entry_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, entry_gid, &ctx);

    var results: [3]Inst = @splat(.{});
    results[0].refinement = map_gid;
    results[1].refinement = iterator_gid;
    results[2].refinement = entry_gid;
    const state = testState(&ctx, &results, &refinements);

    try std.testing.expect(try MemorySafety.call(
        state,
        1,
        iterator_type,
        &.{.{ .inst = 0 }},
        "hash_map.HashMap(u32,u32,hash_map.AutoContext(u32),80).iterator",
    ));
    const iterator = refinements.at(iterator_gid).@"struct";
    try std.testing.expectEqual(map_gid, refinements.at(iterator.fields[0]).pointer.info.to);

    try std.testing.expect(try MemorySafety.call(
        state,
        2,
        entry_type,
        &.{.{ .inst = 1 }},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).Iterator.next",
    ));
    const entry = refinements.at(refinements.at(entry_gid).optional.to).@"struct";
    const returned_key_gid = refinements.at(entry.fields[0]).pointer.info.to;
    const returned_value_gid = refinements.at(entry.fields[1]).pointer.info.to;
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(returned_key_gid).*));
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(returned_value_gid).*));
}

test "allocation stored in caller-owned privileged HashMap is not reported as callee leak" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const hashmap_gid = try refinements.appendEntity(try tag.typeToRefinement(
        .{ .hashmap = .{ .type_id = 200 } },
        &refinements,
    ));
    tag.splatInitCallReturnSlot(&refinements, hashmap_gid, &ctx);
    refinements.at(hashmap_gid).hashmap.allocator_gid = allocator_gid;
    const return_gid = try refinements.appendEntity(.{ .void = {} });
    const base_gid: Gid = @intCast(refinements.list.items.len);

    var results: [5]Inst = @splat(.{});
    results[0].refinement = allocator_gid;
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = base_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 1, .{ .arg = .{ .value = hashmap_gid, .name_id = 1 } });
    try Inst.call(
        state,
        2,
        null,
        .{ .errorunion = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } },
        &.{.{ .inst = 0 }},
        "mem.Allocator.dupe",
    );
    try Inst.apply(state, 3, .{ .@"try" = .{ .src = .{ .inst = 2 } } });
    try Inst.call(
        state,
        4,
        null,
        .{ .errorunion = .{ .to = &.{ .void = {} } } },
        &.{ .{ .inst = 1 }, .{ .inst = 3 }, .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } },
        "hash_map.HashMap([]const u8,u32,hash_map.StringContext,80).put",
    );

    try Inst.onFinish(state);
}

test "call intercepts process args iterator init" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const fqn = "process.Args.iterate";
    const return_type = tag.Type{ .@"struct" = &.{
        .type_id = 2709,
        .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
    } };

    try Inst.call(
        state,
        0,
        shouldNotExecuteProcessArgsOverride,
        return_type,
        &.{},
        fqn,
    );

    const result_gid = results[0].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expect(result_ref.* == .scalar);
    try std.testing.expectEqual(.interned, std.meta.activeTag(result_ref.scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_ref.scalar.analyte.undefined_safety.?));
}

test "call intercepts process args iterator next" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const iterator_slot_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .undefined_safety = .{ .defined = {} },
            .memory_safety = .{ .interned = ctx.meta },
        },
    } });
    const iterator_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = iterator_slot_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = iterator_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    const fqn = "process.Args.Iterator.next";
    const return_type = tag.Type{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };

    try Inst.call(
        state,
        1,
        shouldNotExecuteProcessArgsOverride,
        return_type,
        &.{.{ .inst = 0 }},
        fqn,
    );

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expect(result_ref.* == .optional);
    try std.testing.expectEqual(.interned, std.meta.activeTag(result_ref.optional.analyte.memory_safety.?));

    const payload_ref = refinements.at(result_ref.optional.to);
    try std.testing.expect(payload_ref.* == .pointer);
    try std.testing.expectEqual(.interned, std.meta.activeTag(payload_ref.pointer.analyte.memory_safety.?));

    const region_ref = refinements.at(payload_ref.pointer.info.to);
    try std.testing.expect(region_ref.* == .scalar);
    try std.testing.expectEqual(.region, region_ref.scalar.multiplicity);
    try std.testing.expectEqual(.interned, std.meta.activeTag(region_ref.scalar.analyte.memory_safety.?));
}

test "call intercepts HashMap deallocate and frees metadata allocation" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const metadata_region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const metadata_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = metadata_region_gid,
        .allocator_gid = alloc_gid,
        .type_id = 100,
    } } }, .info = .{
        .to = metadata_region_gid,
    } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{ .to = metadata_ptr_gid } });
    const size_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = metadata_gid;
    fields[1] = size_gid;
    const self_gid = try refinements.appendEntity(.{ .@"struct" = .{ .type_id = 200, .fields = fields } });
    const alias_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = refinements.at(metadata_region_gid).scalar.analyte.memory_safety },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = self_gid;
    results[1].refinement = try refinements.appendEntity(.{ .void = {} });
    const state = testState(&ctx, &results, &refinements);

    const intercepted = try MemorySafety.call(
        state,
        1,
        .{ .void = {} },
        &.{ .{ .inst = 0 }, .{ .inst = 0 } },
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).deallocate",
    );

    try std.testing.expect(intercepted);
    const ms = refinements.at(metadata_region_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .allocated);
    try std.testing.expect(ms.allocated.freed != null);
    const alias_ms = refinements.at(alias_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(alias_ms == .allocated);
    try std.testing.expect(alias_ms.allocated.freed != null);
}

test "destroy of interned pointer reports global memory free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .interned = ctx.meta } },
    } });
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .placeholder = {} } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .interned = ctx.meta } }, .info = .{
        .to = scalar_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try std.testing.expectError(error.FreeGlobalMemory, Inst.call(state, 2, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 1 },
    }, "std.mem.Allocator.destroy"));
}

test "destroy of interned pointer value to allocated pointee frees allocation" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .interned = ctx.meta } },
    } });
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .interned = ctx.meta } }, .info = .{
        .to = scalar_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.call(state, 2, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 1 },
    }, "std.mem.Allocator.destroy");

    const ms = refinements.at(scalar_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .allocated);
    try std.testing.expect(ms.allocated.freed != null);
}

test "looking for escaped stack pointers ends at the placeholder for a recursive type" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try ctx.push_fn("test_func");
    defer ctx.pop_fn();

    var results: [2]Inst = @splat(.{});
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);

    // It is the first entity, so its missing target would be itself
    const placeholder_gid = try refinements.appendEntity(.{ .recursive = .{ .to = 0 } });
    try std.testing.expectEqual(@as(Gid, 0), placeholder_gid);
    const node_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = placeholder_gid } } });
    const return_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = node_gid } } });
    results[0].refinement = node_gid;
    results[1].refinement = return_gid;

    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = return_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };
    try MemorySafety.ret_safe(state, 0, .{ .src = .{ .inst = 0 } });
    try MemorySafety.ret_load(state, 1, .{ .ptr = 1 });
}

test "ret_load of struct with slice pointer field leaves no invalid orphaned memory safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try ctx.push_fn("test_func");
    defer ctx.pop_fn();

    var results: [9]Inst = @splat(.{});
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const caller_meta = core.Meta{ .function = "caller", .file = "caller.zig", .line = 1, .column = 1 };

    const arg_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = try ctx.traceFromMeta(caller_meta), .root_gid = null } } },
    } });
    const arg_region_gid = makeRegion(&refinements, arg_elem_gid);
    const arg_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = try ctx.traceFromMeta(caller_meta), .root_gid = null } } }, .info = .{
        .to = arg_region_gid,
    } } });

    const struct_ty: tag.Type = .{ .@"struct" = &.{
        .type_id = 2706,
        .fields = &.{
            .{ .scalar = .{} },
            .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        },
    } };
    const return_ref = try tag.typeToRefinement(struct_ty, &refinements);
    const return_gid = try refinements.appendEntity(return_ref);
    tag.splatInitCallReturnSlot(&refinements, return_gid, &ctx);

    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = return_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 0, .{ .arg = .{ .value = arg_ptr_gid, .name_id = 1 } });
    try Inst.apply(state, 1, .{ .ret_ptr = .{ .ty = struct_ty } });
    try Inst.apply(state, 2, .{ .struct_field_ptr = .{
        .base = .{ .inst = 1 },
        .field_index = 1,
        .ty = .{ .pointer = .{ .to = &.{
            .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } },
        } } },
        .type_id = 0,
    } });
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .inst = 0 } } });
    try Inst.apply(state, 4, .{ .struct_field_ptr = .{
        .base = .{ .inst = 1 },
        .field_index = 0,
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
        .type_id = 0,
    } });
    try Inst.apply(state, 5, .{ .store = .{ .ptr = .{ .inst = 4 }, .src = .{ .interned = .{ .ip_idx = 109, .ty = .{ .scalar = .{} } } } } });
    try Inst.apply(state, 6, .{ .ret_load = .{ .ptr = 1 } });
    try Inst.mergeEarlyReturns(state);

    for (refinements.list.items[return_gid..], return_gid..) |refinement, idx| {
        @import("memory_safety.zig").testValid(refinement, idx);
    }
}

test "allocation returned through block break is not reported as callee leak" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try ctx.push_fn("allocate_with");
    defer ctx.pop_fn();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const return_ref = try tag.typeToRefinement(.{ .pointer = .{ .to = &.{ .scalar = .{} } } }, &refinements);
    const return_gid = try refinements.appendEntity(return_ref);
    tag.splatInitCallReturnSlot(&refinements, return_gid, &ctx);

    var results: [8]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = return_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.call(state, 1, null, .{ .errorunion = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } }, &.{.{ .inst = 0 }}, "std.mem.Allocator.create");
    try Inst.apply(state, 2, .{ .block = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } } } });
    try Inst.apply(state, 3, .{ .unwrap_errunion_payload = .{ .src = .{ .inst = 1 } } });
    try Inst.apply(state, 4, .{ .br = .{ .block = 2, .src = .{ .inst = 3 } } });
    try Inst.apply(state, 5, .{ .ret_safe = .{ .src = .{ .inst = 2 } } });
    try Inst.mergeEarlyReturns(state);
    try Inst.onFinish(state);
}

test "early error return does not overwrite successful struct pointer payload with interned state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const item_type: tag.Type = .{ .@"struct" = &.{
        .type_id = 101,
        .fields = &.{.{ .scalar = .{} }},
    } };
    const slice_type: tag.Type = .{ .pointer = .{
        .to = &.{ .pointer = .{
            .to = &item_type,
            .multiplicity = .region,
        } },
    } };
    const payload_type: tag.Type = .{ .@"struct" = &.{
        .type_id = 102,
        .fields = &.{ .{ .allocator = .{ .type_id = 100 } }, slice_type, .{ .scalar = .{} } },
    } };
    const return_type: tag.Type = .{ .errorunion = .{ .to = &payload_type } };
    const return_gid = try refinements.appendEntity(try tag.typeToRefinement(return_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, return_gid, &ctx);

    const success_gid = try refinements.appendEntity(try tag.typeToRefinement(return_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, success_gid, &ctx);
    const success_payload_gid = refinements.at(success_gid).errorunion.to;
    const success_payload = refinements.at(success_payload_gid).@"struct";
    const success_slice_gid = success_payload.fields[1];
    const success_slice = &refinements.at(success_slice_gid).pointer;
    success_slice.analyte.memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    refinements.at(success_slice.info.to).pointer.analyte.memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
        .allocator_gid = allocator_gid,
        .type_id = 100,
    } };

    var results: [3]Inst = @splat(.{});
    results[0].refinement = success_gid;
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = success_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 1, .{ .ret_safe = .{
        .src = .{ .interned = .{ .ip_idx = 999, .ty = return_type } },
        .is_error = true,
    } });
    try Inst.apply(state, 2, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });
    try Inst.mergeEarlyReturns(state);

    const merged_payload = refinements.at(refinements.at(return_gid).errorunion.to).@"struct";
    const merged_slice = refinements.at(merged_payload.fields[1]).pointer;
    try std.testing.expectEqual(.stack, std.meta.activeTag(merged_slice.analyte.memory_safety.?));
    try std.testing.expectEqual(.allocated, std.meta.activeTag(
        refinements.at(merged_slice.info.to).pointer.analyte.memory_safety.?,
    ));
}

test "error return preserves allocated return slot and marks payload inactive" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const payload_type: tag.Type = .{ .@"struct" = &.{
        .type_id = 101,
        .fields = &.{.{ .pointer = .{ .to = &.{ .scalar = .{} } } }},
    } };
    const return_type: tag.Type = .{ .errorunion = .{ .to = &payload_type } };
    const return_gid = try refinements.appendEntity(try tag.typeToRefinement(return_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, return_gid, &ctx);
    refinements.at(return_gid).errorunion.analyte.memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = return_gid,
        .allocator_gid = allocator_gid,
        .type_id = 100,
    } };

    var results = [_]Inst{.{}};
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = @intCast(refinements.list.items.len),
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 0, .{ .ret_safe = .{
        .src = .{ .interned = .{ .ip_idx = 999, .ty = return_type } },
        .is_error = true,
    } });

    const returned = early_returns.items[0].refinements;
    try std.testing.expectEqual(.allocated, std.meta.activeTag(
        returned.at(return_gid).errorunion.analyte.memory_safety.?,
    ));
    const payload_gid = returned.at(return_gid).errorunion.to;
    try std.testing.expectEqual(.error_stub, std.meta.activeTag(
        returned.at(payload_gid).@"struct".analyte.memory_safety.?,
    ));
}

test "local pointer slot containing argument allocation is not reported as callee leak" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try ctx.push_fn("stores_arg_pointer");
    defer ctx.pop_fn();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const allocated_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const arg_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = allocated_gid,
    } } });
    const return_gid = try refinements.appendEntity(.{ .void = {} });

    var results: [4]Inst = @splat(.{});
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = return_gid,
        .early_returns = &early_returns,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 0, .{ .arg = .{ .value = arg_ptr_gid, .name_id = 0 } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 0 } } });
    try Inst.apply(state, 3, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
    try Inst.mergeEarlyReturns(state);

    try Inst.onFinish(state);
}

test "ret_safe ignores invalid root gid while collecting argument reachability" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const pointee_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = core.INVALID_GID } } }, .info = .{
        .to = pointee_gid,
    } } });
    const return_gid = try refinements.appendEntity(.{ .void = {} });

    var results: [2]Inst = @splat(.{});
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .base_gid = return_gid,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 0, .{ .arg = .{ .value = ptr_gid, .name_id = 0 } });
    try Inst.apply(state, 1, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } });
}

test "reachable allocations are tracked by allocation root gid, not allocator gid" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const scalar_a = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const scalar_b = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const ptr_a = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_a } } });
    const ptr_b = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_b } } });
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = try ctx.allocator.dupe(Gid, &.{ ptr_a, ptr_b }),
        .type_id = 200,
    } });

    var roots = std.AutoHashMap(Gid, void).init(ctx.allocator);
    defer roots.deinit();
    MemorySafety.collectReachableAllocationsForTest(&refinements, struct_gid, &roots);

    try std.testing.expect(roots.contains(scalar_a));
    try std.testing.expect(roots.contains(scalar_b));
    try std.testing.expect(!roots.contains(alloc_gid));
}

test "reachable allocation collection skips pointer to no-analyte target" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    _ = &ctx;

    const void_gid = try refinements.appendEntity(.void);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = void_gid,
    } } });

    var allocs = std.AutoHashMap(Gid, void).init(std.testing.allocator);
    defer allocs.deinit();

    MemorySafety.collectReachableAllocationsForTest(&refinements, ptr_gid, &allocs);
    try std.testing.expectEqual(@as(usize, 0), allocs.count());
}

test "slice from ptr_add is treated as derived pointer on free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const base_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [5]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = base_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .slice = .{
        .ptr = .{ .inst = 2 },
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
    } });

    try std.testing.expectError(error.FreeFieldPointer, Inst.call(state, 4, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 3 },
    }, "std.mem.Allocator.free"));
}

test "slice from zero ptr_add preserves base pointer provenance on free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const base_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [5]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = base_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 }, .offset_is_zero = true } });
    try Inst.apply(state, 3, .{ .slice = .{
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        .ptr = .{ .inst = 2 },
    } });

    try Inst.call(state, 4, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 3 },
    }, "std.mem.Allocator.free");
}

test "ptr_sub from derived pointer remains derived on free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const base_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [6]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = base_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .ptr_sub = .{ .ptr = .{ .inst = 2 } } });
    try Inst.apply(state, 4, .{ .slice = .{
        .ptr = .{ .inst = 3 },
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
    } });

    try std.testing.expectError(error.FreeFieldPointer, Inst.call(state, 5, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 4 },
    }, "std.mem.Allocator.free"));
}

test "ptr_sub derived provenance survives pointer slot store load before free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const base_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [12]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = base_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .ptr_sub = .{ .ptr = .{ .inst = 2 } } });
    try Inst.apply(state, 4, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } });
    try Inst.apply(state, 5, .{ .store = .{ .ptr = .{ .inst = 4 }, .src = .{ .inst = 3 } } });
    try Inst.apply(state, 6, .{ .bitcast = .{
        .src = .{ .inst = 4 },
        .ty = .{ .pointer = .{ .to = &.{
            .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } },
        } } },
    } });
    try Inst.apply(state, 7, .{ .load = .{ .ptr = .{ .inst = 6 } } });
    try Inst.apply(state, 8, .{ .ptr_add = .{ .ptr = .{ .inst = 7 }, .offset_is_zero = true } });
    try Inst.apply(state, 9, .{ .bitcast = .{
        .src = .{ .inst = 8 },
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
    } });
    try Inst.apply(state, 10, .{ .slice = .{
        .ptr = .{ .inst = 9 },
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
    } });

    try std.testing.expectError(error.FreeFieldPointer, Inst.call(state, 11, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 10 },
    }, "std.mem.Allocator.free"));
}

test "bitcast preserves derived pointer provenance on free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const base_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [6]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = base_ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .bitcast = .{
        .src = .{ .inst = 2 },
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
    } });

    try std.testing.expectError(error.FreeFieldPointer, Inst.call(state, 4, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 3 },
    }, "std.mem.Allocator.free"));
}

test "bitcast to optional pointer initializes copied pointer target memory safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = 0,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    const struct_type = core.Type{ .@"struct" = &.{
        .type_id = 1234,
        .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
        .multiplicity = .region,
        .is_packed = true,
    } };
    try Inst.apply(state, 1, .{ .bitcast = .{
        .src = .{ .inst = 0 },
        .ty = .{ .optional = .{ .to = &.{ .pointer = .{ .to = &struct_type } } } },
    } });

    const opt_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.optional, std.meta.activeTag(opt_ref.*));
    try expectMemorySafetySet(refinements.at(results[1].refinement.?));
    const payload_ref = refinements.at(opt_ref.optional.to);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(payload_ref.*));
    try expectMemorySafetySet(payload_ref);
    try expectMemorySafetySet(refinements.at(payload_ref.pointer.info.to));
}

test "branch orphan ignores allocation reachable through merge-created parent value" {
    var ctx, var parent = initTest();
    defer ctx.deinit();
    defer parent.deinit();

    const alloc_gid = try parent.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const base_len: Gid = @intCast(parent.list.items.len);
    const elem_gid = try parent.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const region_gid = makeRegion(&parent, elem_gid);
    const reachable_ptr_gid = try parent.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    var branch = try parent.clone(ctx.allocator);
    defer branch.deinit();

    var copied = std.AutoHashMap(Gid, void).init(ctx.allocator);
    defer copied.deinit();

    try tag.splatOrphaned(&ctx, &parent, &branch, reachable_ptr_gid, &copied, .{ .branch_merge = .{
        .meta = ctx.meta,
        .branch_type = .cond_br,
        .base_len = base_len,
    } });
}

test "branch orphan matches imported allocation with different parent gid" {
    var ctx, var parent = initTest();
    defer ctx.deinit();
    defer parent.deinit();

    const alloc_gid = try parent.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const base_len: Gid = @intCast(parent.list.items.len);

    var branch = try parent.clone(ctx.allocator);
    defer branch.deinit();

    const branch_elem_gid = try branch.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const branch_region_gid = makeRegion(&branch, branch_elem_gid);
    const branch_ptr_gid = try branch.appendEntity(.{ .pointer = .{ .info = .{ .to = branch_region_gid } } });

    _ = try parent.appendEntity(.{ .void = {} });
    _ = try parent.appendEntity(.{ .void = {} });
    const parent_elem_gid = try parent.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const parent_region_gid = makeRegion(&parent, parent_elem_gid);
    _ = try parent.appendEntity(.{ .pointer = .{ .info = .{ .to = parent_region_gid } } });

    var copied = std.AutoHashMap(Gid, void).init(ctx.allocator);
    defer copied.deinit();

    try tag.splatOrphaned(&ctx, &parent, &branch, branch_ptr_gid, &copied, .{ .branch_merge = .{
        .meta = ctx.meta,
        .branch_type = .cond_br,
        .base_len = base_len,
    } });
}

test "branch orphan matches allocation reachable through copied argument" {
    var ctx, var parent = initTest();
    defer ctx.deinit();
    defer parent.deinit();

    const alloc_gid = try parent.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    var branch = try parent.clone(ctx.allocator);
    defer branch.deinit();

    const arg_elem_gid = try branch.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const arg_ptr_gid = try branch.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = arg_elem_gid,
    } } });
    const arg_struct_gid = try branch.appendEntity(.{ .@"struct" = .{
        .fields = try ctx.allocator.dupe(Gid, &.{arg_ptr_gid}),
        .type_id = 200,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    _ = arg_struct_gid;
    const base_len: Gid = @intCast(branch.list.items.len);

    const orphan_elem_gid = try branch.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const orphan_ptr_gid = try branch.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = orphan_elem_gid,
    } } });

    var copied = std.AutoHashMap(Gid, void).init(ctx.allocator);
    defer copied.deinit();

    try tag.splatOrphaned(&ctx, &parent, &branch, orphan_ptr_gid, &copied, .{ .branch_merge = .{
        .meta = ctx.meta,
        .branch_type = .cond_br,
        .base_len = base_len,
    } });
}

test "early return ignores allocation reachable through copied argument" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    try ctx.push_fn("test_func");
    defer ctx.pop_fn();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const arg_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const arg_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = arg_elem_gid,
    } } });
    const arg_struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = try ctx.allocator.dupe(Gid, &.{arg_ptr_gid}),
        .type_id = 200,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const base_gid: Gid = @intCast(refinements.list.items.len);

    const local_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const local_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = local_elem_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = arg_struct_gid;
    results[1].refinement = local_ptr_gid;
    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = 0,
        .base_gid = base_gid,
        .restrict = .memory_safety,
    };

    try Inst.apply(state, 0, .{ .arg = .{ .value = arg_struct_gid, .name_id = 1 } });
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = null } });
    try Inst.apply(state, 2, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });
}

test "divergent allocated pointer branch result does not orphan alternate allocation" {
    var ctx, var parent = initTest();
    defer ctx.deinit();
    defer parent.deinit();

    const alloc_gid = try parent.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const placeholder_elem = try parent.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .placeholder = {} } },
    } });
    const placeholder_region = makeRegion(&parent, placeholder_elem);
    const parent_ptr = try parent.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = placeholder_region,
    } } });
    const base_len: Gid = @intCast(parent.list.items.len);

    var parent_results = [_]Inst{.{ .refinement = parent_ptr }};
    var branch_results_a = [_]Inst{.{ .refinement = null }};
    var branch_results_b = [_]Inst{.{ .refinement = null }};

    var branch_a = try parent.clone(ctx.allocator);
    defer branch_a.deinit();
    var branch_b = try parent.clone(ctx.allocator);
    defer branch_b.deinit();

    const ptr_a = try appendAllocatedSlice(&ctx, &branch_a, alloc_gid, 10);
    const ptr_b = try appendAllocatedSlice(&ctx, &branch_b, alloc_gid, 20);
    branch_results_a[0].refinement = ptr_a;
    branch_results_b[0].refinement = ptr_b;

    var returns_a = false;
    var returns_b = false;
    const branches = [_]State{
        .{ .ctx = &ctx, .results = &branch_results_a, .refinements = &branch_a, .return_gid = 0, .branch_returns = &returns_a },
        .{ .ctx = &ctx, .results = &branch_results_b, .refinements = &branch_b, .return_gid = 0, .branch_returns = &returns_b },
    };

    try tag.splatMerge(.cond_br, &parent_results, &ctx, &parent, &branches, null, base_len, null);
}

fn appendAllocatedSlice(ctx: *Context, refinements: *Refinements, alloc_gid: Gid, type_id: u32) !Gid {
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = type_id,
        } } },
    } });
    const region_gid = makeRegion(refinements, elem_gid);
    return refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
}

fn expectMemorySafetySet(ref: *const Refinements.Refinement) !void {
    const analyte = switch (ref.*) {
        .scalar => |s| s.analyte,
        .pointer => |p| p.analyte,
        .pointer_union => |p| p.analyte,
        .optional => |o| o.analyte,
        .errorunion => |e| e.analyte,
        .recursive => |r| r.analyte,
        .@"struct" => |s| s.analyte,
        .@"union" => |u| u.analyte,
        .fnptr => |f| f.analyte,
        .allocator => |a| a.analyte,
        .hashmap => |h| h.analyte,
        .void, .noreturn, .unimplemented => return,
    };
    try std.testing.expect(analyte.memory_safety != null);
}

test "load detects use after free" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create allocator refinement
    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create pointee with allocation metadata (simulates created allocation)
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
        } } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_gid } } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Destroy the allocation via call
    const destroy_args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.call(state, 2, null, .{ .void = {} }, destroy_args, "std.mem.Allocator.destroy");

    // Load from freed pointer should error
    const result = Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memcpy detects use after free on dest" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create freed region (dest) - memory_safety on the region (slice allocation)
    const region_gid = try refinements.appendEntity(.{
        .scalar = .{
            .multiplicity = .region,
            .analyte = .{
                .memory_safety = .{
                    .allocated = .{
                        .trace = ctx.captureTrace(),
                        .root_gid = null,
                        .allocator_gid = alloc_gid,
                        .type_id = 100,
                        .freed = .{ .trace = ctx.captureTrace() }, // Already freed
                    },
                },
            },
        },
    });
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    // Create valid source region
    const src_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const src_region_gid = makeRegion(&refinements, src_elem_gid);
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = src_region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // memcpy to freed dest should error
    const result = Inst.apply(state, 2, .{ .memcpy = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memcpy detects use after free on src" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create valid dest region
    const dest_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const dest_region_gid = makeRegion(&refinements, dest_elem_gid);
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = dest_region_gid } } });

    // Create freed source region - memory_safety on the region
    const src_region_gid = try refinements.appendEntity(.{
        .scalar = .{
            .multiplicity = .region,
            .analyte = .{
                .memory_safety = .{
                    .allocated = .{
                        .trace = ctx.captureTrace(),
                        .root_gid = null,
                        .allocator_gid = alloc_gid,
                        .type_id = 100,
                        .freed = .{ .trace = ctx.captureTrace() }, // Already freed
                    },
                },
            },
        },
    });
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = src_region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // memcpy from freed src should error
    const result = Inst.apply(state, 2, .{ .memcpy = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memmove detects use after free on dest" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create freed region (dest) - memory_safety on the region
    const region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
            .freed = .{ .trace = ctx.captureTrace() },
        } } },
    } });
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    // Create valid source
    const src_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const src_region_gid = makeRegion(&refinements, src_elem_gid);
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = src_region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 2, .{ .memmove = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memset detects use after free on dest" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create freed region (dest) - memory_safety on the region
    const region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
            .freed = .{ .trace = ctx.captureTrace() },
        } } },
    } });
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    // Value is just a scalar (the byte value to set)
    const value_gid = try refinements.appendEntity(.{ .scalar = .{} });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = value_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 2, .{ .memset = .{ .dest = .{ .inst = 0 }, .value = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memset_safe detects use after free on dest" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create freed region (dest) - memory_safety on the region
    const region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = alloc_gid,
            .type_id = 100,
            .freed = .{ .trace = ctx.captureTrace() },
        } } },
    } });
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    const value_gid = try refinements.appendEntity(.{ .scalar = .{} });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = value_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 2, .{ .memset_safe = .{ .dest = .{ .inst = 0 }, .value = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseAfterFree, result);
}

test "memcpy succeeds with valid pointers" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create valid dest and src regions (stack allocations)
    const dest_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const dest_region_gid = makeRegion(&refinements, dest_elem_gid);
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = dest_region_gid } } });

    const src_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const src_region_gid = makeRegion(&refinements, src_elem_gid);
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = src_region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Should succeed
    try Inst.apply(state, 2, .{ .memcpy = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
}

test "free on region with null memory_safety does not error" {
    // When a function returns a slice, the region may not have memory_safety tracking.
    // Freeing such a slice should not report "free of global/comptime memory".
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create allocator refinement
    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create a region with NO memory_safety (null) - simulates returned slice
    const region_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Free the slice - should NOT error with FreeGlobalMemory
    const free_args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    // Currently this fails with FreeGlobalMemory, but it should succeed
    try Inst.call(state, 2, null, .{ .void = {} }, free_args, "std.mem.Allocator.free");
}

test "allocator free treats error_stub slice as no-op" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const region_gid = try refinements.appendEntity(.{ .scalar = .{
        .multiplicity = .region,
        .analyte = .{ .memory_safety = .{ .error_stub = {} } },
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 2, null, .{ .void = {} }, &.{
        .{ .inst = 0 },
        .{ .inst = 1 },
    }, "std.mem.Allocator.free");
}

test "ret_safe does not report stack escape when pointer points to allocated memory" {
    // Regression test: When loading a slice/pointer from a struct field, the loaded
    // pointer VALUE gets memory_safety=.stack (it's a copy on the stack).
    // But the POINTEE (region) still has .allocated memory_safety.
    // ret_safe should check the POINTEE's memory_safety, not the pointer's.
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Use refinements' allocator for struct fields to avoid double-free
    const allocator = refinements.list.allocator;

    // Create allocator refinement for type tracking
    _ = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    // Create a region with .allocated memory_safety (simulating heap allocation)
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);

    // Create a pointer with .stack memory_safety (simulating load from struct field)
    // The pointer VALUE is on the stack, but it POINTS TO allocated memory
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
    } } }, .info = .{
        .to = region_gid,
    } } });

    // Create a struct containing this pointer (like Container { .items = ... })
    const fields = try allocator.dupe(Gid, &.{ptr_gid});
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 200,
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = struct_gid;

    ctx.push_fn("test_func") catch unreachable;
    const state = testState(&ctx, &results, &refinements);

    // ret_safe should NOT report a stack escape - the pointee is .allocated, not .stack
    try Inst.apply(state, 1, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });

    // Test passes if we get here without error
    // refinements.deinit() handles cleanup of all fields
}

/// Return one of two nodes that refer to each other.
fn returnRing(other_is_local: bool) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    ctx.push_fn("test_func") catch unreachable;
    _ = try refinements.appendEntity(.{ .scalar = .{} }); // where the returned value goes

    const fields_a = try refinements.list.allocator.alloc(Gid, 1);
    const a = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields_a, .type_id = 200 } });
    const fields_b = try refinements.list.allocator.alloc(Gid, 1);
    fields_b[0] = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = a } } });
    const b = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields_b, .type_id = 200 } });
    fields_a[0] = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = b } } });
    if (other_is_local) {
        refinements.at(b).@"struct".analyte.memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    }

    var results: [2]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = a } } });
    try Inst.apply(testState(&ctx, &results, &refinements), 1, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });
}

test "ret_safe checks values that refer to each other" {
    try returnRing(false);
    try std.testing.expectError(error.StackPointerEscape, returnRing(true));
}

test "init with runtime leaves memory_safety null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a scalar refinement with null analytes
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });

    // Call init with runtime - should NOT set memory_safety
    tag.splatInit(&refinements, scalar_gid, &ctx, .runtime);

    // Verify memory_safety is still null
    const ms = refinements.at(scalar_gid).scalar.analyte.memory_safety;
    try std.testing.expect(ms == null);
}

test "init with defined sets memory_safety to interned" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a scalar refinement with null analytes
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });

    // Call init with defined - should set memory_safety to interned
    tag.splatInit(&refinements, scalar_gid, &ctx, .defined);

    // Verify memory_safety is interned
    const ms = refinements.at(scalar_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .interned);
}

test "init with undefined sets memory_safety to interned" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a scalar refinement with null analytes
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });

    // Call init with undefined - should set memory_safety to interned
    tag.splatInit(&refinements, scalar_gid, &ctx, .undefined);

    // Verify memory_safety is interned
    const ms = refinements.at(scalar_gid).scalar.analyte.memory_safety.?;
    try std.testing.expect(ms == .interned);
}

test "block initializes memory_safety for pointer types" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const nested_type = tag.Type{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
    try Inst.apply(state, 0, .{ .block = .{ .ty = nested_type } });

    const ptr_gid = results[0].refinement.?;
    const ptr_ref = refinements.at(ptr_gid).*;
    try std.testing.expectEqual(.pointer, std.meta.activeTag(ptr_ref));

    const ptr_ms = ptr_ref.pointer.analyte.memory_safety.?;
    try std.testing.expectEqual(.stack, std.meta.activeTag(ptr_ms));

    const region_gid = ptr_ref.pointer.info.to;
    const region_ref = refinements.at(region_gid).*;
    try std.testing.expectEqual(.region, region_ref.getMultiplicity());
    const region_ms = region_ref.scalar.analyte.memory_safety.?;
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(region_ms));

    const scalar_gid = region_gid;
    const scalar_ref = refinements.at(scalar_gid).*;
    try std.testing.expectEqual(.scalar, std.meta.activeTag(scalar_ref));
    const scalar_ms = scalar_ref.scalar.analyte.memory_safety.?;
    try std.testing.expectEqual(.placeholder, std.meta.activeTag(scalar_ms));
}

test "splatMerge propagates optional wrapper memory_safety from branches" {
    const allocator = std.testing.allocator;
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    ctx.meta.function = "merge_test";
    ctx.meta.file = "merge_test.zig";
    ctx.meta.line = 10;

    const payload_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = payload_gid } });

    var results: [1]Inst = @splat(.{});
    results[0].refinement = opt_gid;

    var branch1_refinements = try refinements.clone(allocator);
    defer branch1_refinements.deinit();
    var branch2_refinements = try refinements.clone(allocator);
    defer branch2_refinements.deinit();

    branch1_refinements.at(opt_gid).optional.analyte.memory_safety = .{ .stack = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
    } };
    branch2_refinements.at(opt_gid).optional.analyte.memory_safety = .{ .stack = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
    } };

    var branch1_results = results;
    var branch2_results = results;
    const branches = [_]State{
        testState(&ctx, &branch1_results, &branch1_refinements),
        testState(&ctx, &branch2_results, &branch2_refinements),
    };

    try tag.splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);

    try std.testing.expect(refinements.at(opt_gid).optional.analyte.memory_safety != null);
    try std.testing.expect(refinements.at(opt_gid).optional.analyte.memory_safety.? == .stack);
}

test "splatMerge propagates region wrapper memory_safety from branches" {
    const allocator = std.testing.allocator;
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    ctx.meta.function = "merge_test";
    ctx.meta.file = "merge_test.zig";
    ctx.meta.line = 20;

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);

    var results: [1]Inst = @splat(.{});
    results[0].refinement = region_gid;

    var branch1_refinements = try refinements.clone(allocator);
    defer branch1_refinements.deinit();
    var branch2_refinements = try refinements.clone(allocator);
    defer branch2_refinements.deinit();

    branch1_refinements.at(region_gid).scalar.analyte.memory_safety = .{ .interned = ctx.meta };
    branch2_refinements.at(region_gid).scalar.analyte.memory_safety = .{ .interned = ctx.meta };

    var branch1_results = results;
    var branch2_results = results;
    const branches = [_]State{
        testState(&ctx, &branch1_results, &branch1_refinements),
        testState(&ctx, &branch2_results, &branch2_refinements),
    };

    try tag.splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);

    try std.testing.expect(refinements.at(region_gid).scalar.analyte.memory_safety != null);
    try std.testing.expect(refinements.at(region_gid).scalar.analyte.memory_safety.? == .interned);
}

test "memcpy propagates region element memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const dest_elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const dest_region_gid = makeRegion(&refinements, dest_elem_gid);
    const dest_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = dest_region_gid,
    } } });

    const src_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .interned = ctx.meta } },
    } });
    const src_region_gid = makeRegion(&refinements, src_elem_gid);
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = src_region_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = dest_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 2, .{ .memcpy = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });

    try std.testing.expectEqual(.interned, std.meta.activeTag(refinements.at(dest_elem_gid).scalar.analyte.memory_safety.?));
}

test "boolean ops set result memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const dummy_src = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .bool_or = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 1, .{ .bool_and = .{ .lhs = dummy_src, .rhs = dummy_src } });

    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(results[0].refinement.?).scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(results[1].refinement.?).scalar.analyte.memory_safety.?));
}

test "scalar arithmetic cast and unary ops set result memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [29]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const dummy_src = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .shr = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 1, .{ .shl = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 2, .{ .mul = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 3, .{ .min = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 4, .{ .not = .{ .src = dummy_src } });
    try Inst.apply(state, 5, .{ .trunc = .{ .src = dummy_src } });
    try Inst.apply(state, 6, .{ .clz = .{ .src = dummy_src } });
    try Inst.apply(state, 7, .{ .bit_or = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 8, .{ .xor = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 9, .{ .sqrt = .{ .src = dummy_src } });
    try Inst.apply(state, 10, .{ .sin = .{ .src = dummy_src } });
    try Inst.apply(state, 11, .{ .cos = .{ .src = dummy_src } });
    try Inst.apply(state, 12, .{ .tan = .{ .src = dummy_src } });
    try Inst.apply(state, 13, .{ .exp = .{ .src = dummy_src } });
    try Inst.apply(state, 14, .{ .exp2 = .{ .src = dummy_src } });
    try Inst.apply(state, 15, .{ .log = .{ .src = dummy_src } });
    try Inst.apply(state, 16, .{ .log2 = .{ .src = dummy_src } });
    try Inst.apply(state, 17, .{ .log10 = .{ .src = dummy_src } });
    try Inst.apply(state, 18, .{ .floor = .{ .src = dummy_src } });
    try Inst.apply(state, 19, .{ .ceil = .{ .src = dummy_src } });
    try Inst.apply(state, 20, .{ .round = .{ .src = dummy_src } });
    try Inst.apply(state, 21, .{ .trunc_float = .{ .src = dummy_src } });
    try Inst.apply(state, 22, .{ .neg = .{ .src = dummy_src } });
    try Inst.apply(state, 23, .{ .abs = .{ .src = dummy_src } });
    try Inst.apply(state, 24, .{ .popcount = .{ .src = dummy_src } });
    try Inst.apply(state, 25, .{ .byte_swap = .{ .src = dummy_src } });
    try Inst.apply(state, 26, .{ .bit_reverse = .{ .src = dummy_src } });
    try Inst.apply(state, 27, .{ .fpext = .{ .src = dummy_src } });
    try Inst.apply(state, 28, .{ .intcast_safe = .{ .src = dummy_src } });

    for (0..29) |i| {
        try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(results[i].refinement.?).scalar.analyte.memory_safety.?));
    }
}

test "select reduce and predicate queries set result memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [7]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const dummy_src = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .select = .{ .mask = dummy_src, .a = dummy_src, .b = dummy_src } });
    try Inst.apply(state, 1, .{ .reduce = .{ .src = .{ .inst = 0 } } });
    try Inst.apply(state, 2, .{ .error_set_has_value = .{ .src = dummy_src } });
    try Inst.apply(state, 3, .{ .is_err = .{ .src = dummy_src } });
    try Inst.apply(state, 4, .{ .is_err_ptr = .{ .src = dummy_src } });
    try Inst.apply(state, 5, .{ .is_non_err_ptr = .{ .src = dummy_src } });
    try Inst.apply(state, 6, .{ .is_named_enum_value = .{ .src = dummy_src } });

    for (0..7) |i| {
        try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(results[i].refinement.?).scalar.analyte.memory_safety.?));
    }
}

test "shift overflow op sets result memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const dummy_src = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .shl_with_overflow = .{ .lhs = dummy_src, .rhs = dummy_src } });

    const result_gid = results[0].refinement.?;
    const result = refinements.at(result_gid).@"struct";
    try std.testing.expectEqual(.stack, std.meta.activeTag(result.analyte.memory_safety.?));
    for (result.fields) |field_gid| {
        try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(field_gid).scalar.analyte.memory_safety.?));
    }
}

test "store interned pointer initializes destination pointer target memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);
    const pointer_slot_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = region_gid,
    } } });
    const slot_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = pointer_slot_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = slot_ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 1, .{ .store = .{
        .ptr = .{ .inst = 0 },
        .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } },
    } });

    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(pointer_slot_gid).pointer.analyte.memory_safety.?));
    try std.testing.expectEqual(.interned, std.meta.activeTag(refinements.at(region_gid).scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.interned, std.meta.activeTag(refinements.at(elem_gid).scalar.analyte.memory_safety.?));
}

test "store interned struct initializes destination fields memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = try ctx.allocator.dupe(Gid, &.{scalar_gid}),
        .type_id = 100,
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = struct_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 1, .{ .store = .{
        .ptr = .{ .inst = 0 },
        .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .scalar = .{} }} } } } },
    } });

    try std.testing.expectEqual(.interned, std.meta.activeTag(refinements.at(struct_gid).@"struct".analyte.memory_safety.?));
    try std.testing.expectEqual(.interned, std.meta.activeTag(refinements.at(scalar_gid).scalar.analyte.memory_safety.?));
}

test "store pointer into pointer slot does not paint old target as allocated" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const old_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const old_region_gid = makeRegion(&refinements, old_elem_gid);
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = old_region_gid,
    } } });
    const slot_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = slot_gid,
    } } });

    const new_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = allocator_gid,
            .type_id = 100,
        } } },
    } });
    const new_region_gid = makeRegion(&refinements, new_elem_gid);
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = new_region_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = slot_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });

    try std.testing.expectEqual(new_region_gid, refinements.at(slot_gid).pointer.info.to);
    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(old_region_gid).scalar.analyte.memory_safety.?));
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(new_region_gid).scalar.analyte.memory_safety.?));
}

test "a pointer slot on the heap stays there when a pointer is stored" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const heap: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = allocator_gid, .type_id = 1, .root_gid = null } };
    const old = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .placeholder = {} }, .undefined_safety = .{ .defined = {} } } } });
    const new = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = stack, .undefined_safety = .{ .defined = {} } } } });
    const slot = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = heap, .undefined_safety = .{ .defined = {} } }, .info = .{ .to = old } } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = stack, .undefined_safety = .{ .defined = {} } }, .info = .{ .to = slot } } });
    results[1].refinement = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = stack, .undefined_safety = .{ .defined = {} } }, .info = .{ .to = new } } });

    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectEqual(new, refinements.at(slot).pointer.info.to);
    try std.testing.expect(refinements.at(slot).pointer.analyte.memory_safety.? == .allocated);
}

test "store pointer into pointer slot reports clobbered live allocation" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{
        .type_id = 100,
        .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } },
    } });
    const old_scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = allocator_gid,
            .type_id = 100,
        } } },
    } });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = old_scalar_gid,
    } } });
    const slot_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = slot_gid,
    } } });
    const new_scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .allocated = .{
            .trace = ctx.captureTrace(),
            .root_gid = null,
            .allocator_gid = allocator_gid,
            .type_id = 100,
        } } },
    } });
    const src_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } }, .info = .{
        .to = new_scalar_gid,
    } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = slot_ptr_gid;
    results[1].refinement = src_ptr_gid;

    const state = testState(&ctx, &results, &refinements);
    try std.testing.expectError(error.MemoryLeak, Inst.apply(state, 2, .{ .store = .{
        .ptr = .{ .inst = 0 },
        .src = .{ .inst = 1 },
    } }));
}

test "aggregate_init sets struct container memory_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const dummy_src = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .scalar = .{} }} } },
        .elements = &.{dummy_src},
    } });

    const struct_gid = results[0].refinement.?;
    try std.testing.expectEqual(.stack, std.meta.activeTag(refinements.at(struct_gid).@"struct".analyte.memory_safety.?));
}

test "aggregate_init with privileged hashmap leaves no uninitialized orphan storage" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const hashmap_type: tag.Type = .{ .hashmap = .{ .type_id = 200 } };
    const hashmap_gid = try refinements.appendEntity(try tag.typeToRefinement(hashmap_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, hashmap_gid, &ctx);

    var results: [2]Inst = @splat(.{});
    results[0].refinement = hashmap_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 201, .fields = &.{hashmap_type} } },
        .elements = &.{.{ .inst = 0 }},
    } });

    for (refinements.list.items, 0..) |refinement, idx| {
        @import("memory_safety.zig").testValid(refinement, idx);
    }
}

test "aggregate_init initializes allocator pointer and interned scalar fields" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const allocator_type: tag.Type = .{ .allocator = .{ .type_id = 100 } };
    const buffer_type: tag.Type = .{ .pointer = .{
        .to = &.{ .pointer = .{
            .to = &.{ .scalar = .{} },
            .multiplicity = .region,
        } },
    } };
    const allocator_gid = try refinements.appendEntity(try tag.typeToRefinement(allocator_type, &refinements));
    const buffer_gid = try refinements.appendEntity(try tag.typeToRefinement(buffer_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, allocator_gid, &ctx);
    tag.splatInitCallReturnSlot(&refinements, buffer_gid, &ctx);

    var results: [3]Inst = @splat(.{});
    results[0].refinement = allocator_gid;
    results[1].refinement = buffer_gid;
    const state = testState(&ctx, &results, &refinements);
    const zero = tag.Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 2, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{
            .type_id = 101,
            .fields = &.{ allocator_type, buffer_type, .{ .scalar = .{} }, .{ .scalar = .{} }, .{ .scalar = .{} } },
        } },
        .elements = &.{ .{ .inst = 0 }, .{ .inst = 1 }, zero, zero, zero },
    } });

    for (refinements.list.items, 0..) |refinement, idx| {
        @import("memory_safety.zig").testValid(refinement, idx);
    }
}

/// A pointer union over regions with the given memory states.
fn appendRegionUnion(refinements: *Refinements, regions: *[2]Gid, states: [2]MemorySafety) !Gid {
    for (regions, states) |*region, state| {
        region.* = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = state } } });
    }
    return refinements.appendEntity(.{ .pointer_union = .{
        .members = try std.testing.allocator.dupe(Refinements.Refinement.PointerInfo, &.{ .{ .to = regions[0] }, .{ .to = regions[1] } }),
    } });
}

test "remap of a pointer union allocates the new region and frees allocated candidates" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    var regions: [2]Gid = undefined;
    const old_gid = try appendRegionUnion(&refinements, &regions, .{
        .{ .placeholder = {} },
        .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = alloc_gid, .type_id = 100, .root_gid = null } },
    });
    const new_region = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    const new_ptr = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = new_region } } });
    const result_gid = try refinements.appendEntity(.{ .optional = .{ .to = new_ptr } });

    MemorySafety.remap_setup(&refinements, &ctx, true, old_gid, result_gid);

    const new_ms = refinements.at(new_region).scalar.analyte.memory_safety.?;
    try std.testing.expectEqual(alloc_gid, new_ms.allocated.allocator_gid);
    try std.testing.expect(new_ms.allocated.freed == null);
    try std.testing.expect(refinements.at(regions[0]).scalar.analyte.memory_safety.? == .placeholder);
    try std.testing.expect(refinements.at(regions[1]).scalar.analyte.memory_safety.?.allocated.freed != null);
}

test "free of a slice that is either a constant or an allocation frees the allocation" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // items = &.{}, replaced by an allocation on one path: freeing an empty slice is a no-op.
    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    var regions: [2]Gid = undefined;
    const slice_gid = try appendRegionUnion(&refinements, &regions, .{
        .{ .interned = ctx.meta },
        .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = alloc_gid, .type_id = 100, .root_gid = null } },
    });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = slice_gid;
    const args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.call(testState(&ctx, &results, &refinements), 2, null, .{ .void = {} }, args, "std.mem.Allocator.free");

    try std.testing.expect(refinements.at(regions[0]).scalar.analyte.memory_safety.? == .interned);
    try std.testing.expect(refinements.at(regions[1]).scalar.analyte.memory_safety.?.allocated.freed != null);
}

test "free of a slice that can only be a constant is reported" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    var regions: [2]Gid = undefined;
    const slice_gid = try appendRegionUnion(&refinements, &regions, .{ .{ .interned = ctx.meta }, .{ .interned = ctx.meta } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = alloc_gid;
    results[1].refinement = slice_gid;
    const args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try std.testing.expectError(
        error.FreeGlobalMemory,
        Inst.call(testState(&ctx, &results, &refinements), 2, null, .{ .void = {} }, args, "std.mem.Allocator.free"),
    );
}

const FinishCase = struct { top_level_return: bool = false, uses_ret_ptr: bool = false };

/// Finish a function whose table still shows an unfreed local allocation, after a
/// nested path has returned.
fn finishAfterNestedReturn(case: FinishCase) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);
    const heap_gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 100,
        .root_gid = null,
    } } } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = heap_gid } } });
    if (case.uses_ret_ptr) results[1].inst_tag = .{ .ret_ptr = .{ .ty = .{ .scalar = .{} } } };
    if (case.top_level_return) results[2].inst_tag = .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .void = {} } } } } };

    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, std.testing.allocator);
    const snapshot = try std.testing.allocator.create(Refinements);
    snapshot.* = try refinements.clone(std.testing.allocator);

    var state = testState(&ctx, &results, &refinements);
    state.return_gid = return_gid;
    state.base_gid = base_gid;
    state.early_returns = &early_returns;
    try early_returns.append(std.testing.allocator, .{ .ctx = &ctx, .results = &results, .refinements = snapshot, .return_gid = return_gid });
    try Inst.onFinish(state);
}

test "onFinish ignores stale locals when every path returned from a nested block" {
    // while (true) { ... return; } never reaches the end of the function.
    try finishAfterNestedReturn(.{});
}

test "onFinish reports a leaked local when the function returns at top level" {
    try std.testing.expectError(error.MemoryLeak, finishAfterNestedReturn(.{ .top_level_return = true }));
}

test "onFinish reports a leaked local in functions returning through ret_ptr" {
    // ret_load has no leak check of its own.
    try std.testing.expectError(error.MemoryLeak, finishAfterNestedReturn(.{ .uses_ret_ptr = true }));
}

/// Free a slice with two allocated candidates through the given allocator.
fn freeUnionWith(owner_type: u32, freeing_type: u32) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const owner_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = owner_type } });
    // The same allocator passed through a call or struct field is a separate entity.
    const freeing_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = freeing_type } });
    const owned: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = owner_gid, .type_id = owner_type, .root_gid = null } };
    var regions: [2]Gid = undefined;
    const slice_gid = try appendRegionUnion(&refinements, &regions, .{ owned, owned });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = freeing_gid;
    results[1].refinement = slice_gid;
    const args = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.call(testState(&ctx, &results, &refinements), 2, null, .{ .void = {} }, args, "std.mem.Allocator.free");
}

test "free of a pointer union accepts a copy of the owning allocator" {
    try freeUnionWith(100, 100);
}

test "free of a pointer union rejects a different allocator type" {
    try std.testing.expectError(error.MismatchedAllocator, freeUnionWith(100, 200));
}

/// Look up a value in a three-entry map whose table starts with `padding` unrelated
/// entities, so that over a range of paddings the table grows at every possible step.
fn lookUpWithPadding(comptime method: []const u8, return_type: tag.Type, padding: usize) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    for (0..padding) |_| _ = try refinements.appendEntity(.void);
    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    const map_gid = try refinements.appendEntity(try tag.typeToRefinement(.{ .hashmap = .{ .type_id = 1 } }, &refinements));
    MemorySafety.paintSpatialMemory(&refinements, map_gid, stack);
    const entries = try std.testing.allocator.alloc(Refinements.Refinement.HashMapRef.Entry, 3);
    for (entries) |*entry| {
        const gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = stack } } });
        entry.* = .{ .key = gid, .value = gid };
    }
    std.testing.allocator.free(refinements.at(map_gid).hashmap.entries);
    refinements.at(map_gid).hashmap.entries = entries;

    var results: [2]Inst = @splat(.{});
    results[0].refinement = map_gid;
    const args = &[_]tag.Src{ .{ .inst = 0 }, .{ .interned = .{ .ip_idx = 9, .ty = .{ .scalar = .{} } } } };
    try Inst.call(testState(&ctx, &results, &refinements), 1, null, return_type, args, "hash_map.HashMap(u32,u32,hash_map.AutoContext(u32),80)." ++ method);

    // The looked-up value is a view over all entries, marked as a region.
    const payload = refinements.at(results[1].refinement.?).optional.to;
    const value_gid = switch (refinements.at(payload).*) {
        .pointer => |p| p.info.to,
        else => payload,
    };
    try std.testing.expectEqual(.region, refinements.at(value_gid).getMultiplicity());
    try std.testing.expect(refinements.at(value_gid).scalar.analyte.memory_safety.? == .stack);
}

test "hashmap get survives table growth at any point" {
    for (0..80) |padding| try lookUpWithPadding("get", .{ .optional = .{ .to = &.{ .scalar = .{} } } }, padding);
}

test "hashmap valueIterator survives table growth at any point" {
    const iterator_type: tag.Type = .{ .@"struct" = &.{ .type_id = 201, .fields = &.{
        .{ .scalar = .{} },
        .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
        .{ .pointer = .{ .to = &.{ .scalar = .{} } } },
    } } };
    for (0..80) |padding| try iterateWithPadding(iterator_type, padding);
}

fn iterateWithPadding(iterator_type: tag.Type, padding: usize) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    for (0..padding) |_| _ = try refinements.appendEntity(.void);
    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    const map_gid = try refinements.appendEntity(try tag.typeToRefinement(.{ .hashmap = .{ .type_id = 1 } }, &refinements));
    MemorySafety.paintSpatialMemory(&refinements, map_gid, stack);
    const value_gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = stack } } });
    const entries = try std.testing.allocator.alloc(Refinements.Refinement.HashMapRef.Entry, 1);
    entries[0] = .{ .key = value_gid, .value = value_gid };
    std.testing.allocator.free(refinements.at(map_gid).hashmap.entries);
    refinements.at(map_gid).hashmap.entries = entries;

    var results: [2]Inst = @splat(.{});
    results[0].refinement = map_gid;
    try Inst.call(testState(&ctx, &results, &refinements), 1, null, iterator_type, &.{.{ .inst = 0 }}, "hash_map.HashMap(u32,u32,hash_map.AutoContext(u32),80).valueIterator");

    const fields = refinements.at(results[1].refinement.?).@"struct".fields;
    const values_gid = refinements.at(fields[2]).pointer.info.to;
    try std.testing.expect(refinements.at(values_gid).scalar.analyte.memory_safety.? == .stack);
}

test "hashmap getPtr survives table growth at any point" {
    for (0..80) |padding| try lookUpWithPadding("getPtr", .{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } }, padding);
}

/// Call next() twice on an iterator over pointer values, freeing the yielded targets
/// in between. `targets` gives the allocation each entry points to.
fn iterateFreeing(comptime entry_iterator: bool, freed_before: bool, targets: []const usize) ![2]usize {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator = std.testing.allocator;

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const map_gid = try refinements.appendEntity(try tag.typeToRefinement(.{ .hashmap = .{ .type_id = 200 } }, &refinements));
    const allocation: MemorySafety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
        .allocator_gid = allocator_gid,
        .type_id = 100,
    } };
    refinements.at(map_gid).hashmap.analyte.memory_safety = allocation;

    var allocations: [2]Gid = undefined;
    for (&allocations) |*gid| gid.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = allocation } } });
    const entries = try allocator.alloc(Refinements.Refinement.HashMapRef.Entry, targets.len);
    for (entries, targets) |*entry, target| entry.* = .{
        .key = try refinements.appendEntity(.{ .scalar = .{} }),
        .value = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = allocations[target] } } }),
    };
    allocator.free(refinements.at(map_gid).hashmap.entries);
    refinements.at(map_gid).hashmap.entries = entries;

    const pointer_type: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const value_type: tag.Type = .{ .pointer = .{ .to = &pointer_type } };
    const map_pointer: tag.Type = .{ .pointer = .{ .to = &.{ .hashmap = .{ .type_id = 200 } } } };
    const iterator_type: tag.Type = if (entry_iterator)
        .{ .@"struct" = &.{ .type_id = 201, .fields = &.{ map_pointer, .{ .scalar = .{} } } } }
    else
        .{ .@"struct" = &.{ .type_id = 201, .fields = &.{ .{ .scalar = .{} }, pointer_type, value_type } } };
    const next_type: tag.Type = if (entry_iterator)
        .{ .optional = .{ .to = &.{ .@"struct" = &.{ .type_id = 202, .fields = &.{ pointer_type, value_type } } } } }
    else
        .{ .optional = .{ .to = &value_type } };

    const freed_now = @import("memory_safety.zig").Free{ .trace = ctx.captureTrace() };
    if (freed_before) refinements.at(allocations[0]).scalar.analyte.memory_safety.?.allocated.freed = freed_now;

    var results: [4]Inst = @splat(.{});
    results[0].refinement = map_gid;
    const state = testState(&ctx, &results, &refinements);
    const prefix = "hash_map.Custom(u8,*u8,hash_map.AutoContext(u8),80).";
    try Inst.call(state, 1, null, iterator_type, &.{.{ .inst = 0 }}, prefix ++ if (entry_iterator) "iterator" else "valueIterator");

    var freed_targets: [2]usize = .{ 0, 0 };
    for (&freed_targets, 2..) |*count, index| {
        try Inst.call(state, index, null, next_type, &.{.{ .inst = 1 }}, prefix ++ if (entry_iterator) "Iterator.next" else "FieldIterator(*u8).next");
        const payload = refinements.at(results[index].refinement.?).optional.to;
        const value_pointer = if (entry_iterator) refinements.at(payload).@"struct".fields[1] else payload;
        const value = refinements.at(refinements.at(value_pointer).pointer.info.to);
        const single: []const Refinements.Refinement.PointerInfo = switch (value.*) {
            .pointer => |*p| @as(*const [1]Refinements.Refinement.PointerInfo, &p.info),
            .pointer_union => |p| p.members,
            else => unreachable,
        };
        for (single) |member| {
            const target = &refinements.at(member.to).scalar.analyte.memory_safety.?.allocated;
            if (target.freed != null) count.* += 1;
            target.freed = freed_now;
        }
    }
    // The allocations of the known entries stay freed.
    for (targets) |target| try std.testing.expect(refinements.at(allocations[target]).scalar.analyte.memory_safety.?.allocated.freed != null);
    return freed_targets;
}

test "hashmap iterators do not yield an entry freed by an earlier pass again" {
    inline for (.{ false, true }) |entry_iterator| {
        try std.testing.expectEqual([2]usize{ 0, 0 }, try iterateFreeing(entry_iterator, false, &.{0}));
        try std.testing.expectEqual([2]usize{ 0, 0 }, try iterateFreeing(entry_iterator, false, &.{ 0, 1 }));
    }
}

test "hashmap iterators yield entries freed before the iteration started" {
    inline for (.{ false, true }) |entry_iterator| {
        const freed = try iterateFreeing(entry_iterator, true, &.{ 0, 1 });
        try std.testing.expectEqual(1, freed[0]);
    }
}

test "hashmap iterators yield memory shared by two entries again" {
    inline for (.{ false, true }) |entry_iterator| {
        const freed = try iterateFreeing(entry_iterator, false, &.{ 0, 0 });
        try std.testing.expect(freed[1] > 0);
    }
}

/// Merge two loop exits: `early` with the iterator in the given state and nothing
/// freed, and a later one where the map's only allocation was freed. Returns whether
/// the allocation counts as freed afterwards.
fn mergeIteratorExits(entry_iterator: bool, early: Refinements.Refinement.Iteration, in_map: bool) !bool {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator = std.testing.allocator;

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    const allocation_gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .root_gid = null,
        .allocator_gid = allocator_gid,
        .type_id = 100,
    } } } } });
    const other_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = if (in_map) allocation_gid else other_gid } } });
    const map_gid = try refinements.appendEntity(try tag.typeToRefinement(.{ .hashmap = .{ .type_id = 200 } }, &refinements));
    const entries = try allocator.alloc(Refinements.Refinement.HashMapRef.Entry, 1);
    entries[0] = .{ .key = other_gid, .value = slot_gid };
    allocator.free(refinements.at(map_gid).hashmap.entries);
    refinements.at(map_gid).hashmap.entries = entries;

    const view_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = if (entry_iterator) map_gid else slot_gid } } });
    const fields = try allocator.dupe(Gid, if (entry_iterator) &.{ view_gid, other_gid } else &.{ other_gid, other_gid, view_gid });
    const iterator_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 201 } });

    var early_refinements = try refinements.clone(allocator);
    defer early_refinements.deinit();
    early_refinements.at(iterator_gid).@"struct".iteration = early;
    var late_refinements = try refinements.clone(allocator);
    defer late_refinements.deinit();
    late_refinements.at(iterator_gid).@"struct".iteration = .repeated;
    late_refinements.at(allocation_gid).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };

    var results: [1]Inst = @splat(.{});
    const branches = [_]?State{ testState(&ctx, &results, &early_refinements), testState(&ctx, &results, &late_refinements) };
    try MemorySafety.merge(&ctx, .loop, &refinements, allocation_gid, &branches, &.{ allocation_gid, allocation_gid });
    return refinements.at(allocation_gid).scalar.analyte.memory_safety.?.allocated.freed != null;
}

test "loop merge ignores the exit where a hashmap iterator skipped its entries" {
    for ([_]bool{ false, true }) |entry_iterator| {
        try std.testing.expect(try mergeIteratorExits(entry_iterator, .skipped, true));
    }
}

test "loop merge counts other exits that did not free hashmap entries" {
    for ([_]bool{ false, true }) |entry_iterator| {
        // Left by break after the first next(), or the allocation is not in the map.
        try std.testing.expect(!try mergeIteratorExits(entry_iterator, .{ .first = 0 }, true));
        try std.testing.expect(!try mergeIteratorExits(entry_iterator, .repeated, true));
        try std.testing.expect(!try mergeIteratorExits(entry_iterator, .skipped, false));
    }
}

test "null result of the first hashmap next marks the iterator as skipped" {
    const Iteration = Refinements.Refinement.Iteration;
    const Case = struct { branch: bool, start: Iteration, expected: std.meta.Tag(Iteration) };
    for ([_]Case{
        .{ .branch = false, .start = .{ .first = 0 }, .expected = .skipped },
        .{ .branch = true, .start = .{ .first = 0 }, .expected = .first },
        .{ .branch = false, .start = .{ .first = 9 }, .expected = .first },
        .{ .branch = false, .start = .repeated, .expected = .repeated },
    }) |case| {
        var ctx, var refinements = initTest();
        defer ctx.deinit();
        defer refinements.deinit();
        const optional_gid = try refinements.appendEntity(.{ .optional = .{ .to = 1 } });
        _ = try refinements.appendEntity(.{ .scalar = .{} });
        const iterator_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = &.{}, .type_id = 201, .iteration = case.start } });

        var results: [2]Inst = @splat(.{});
        results[0].refinement = optional_gid;
        results[1].inst_tag = .{ .is_non_null = .{ .src = .{ .inst = 0 } } };
        try MemorySafety.cond_br(testState(&ctx, &results, &refinements), 0, .{ .branch = case.branch, .condition_idx = 1 });
        try std.testing.expectEqual(case.expected, std.meta.activeTag(refinements.at(iterator_gid).@"struct".iteration));
    }
}

fn expectInternedElements(_: *Context, refinements: *Refinements, return_gid: Gid, args: []const Gid) anyerror!Gid {
    const elements = refinements.at(refinements.at(args[0]).pointer.info.to);
    try std.testing.expect(elements.scalar.analyte.memory_safety.? == .interned);
    return return_gid;
}

test "the elements of a constant slice that is passed to a function are interned" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 0, expectInternedElements, .{ .scalar = .{} }, &.{
        .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } },
    }, "test.readsSlice");
}

test "the elements of a constant slice that a function returns are interned" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    var state = testState(&ctx, &results, &refinements);
    const slice_type: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
    state.return_gid = try refinements.appendEntity(try tag.typeToRefinement(slice_type, &refinements));
    tag.splatInitCallReturnSlot(&refinements, state.return_gid, &ctx);
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    state.early_returns = &early_returns;

    try Inst.apply(state, 0, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 1, .ty = slice_type } } } });

    const returned = early_returns.items[0].refinements;
    const elements = returned.at(returned.at(state.return_gid).pointer.info.to);
    try std.testing.expect(elements.scalar.analyte.memory_safety.? == .interned);
}

test "slices nested in a constant point to interned elements" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const slice: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
    const types = [_]tag.Type{
        .{ .pointer = .{ .to = &slice } },
        .{ .optional = .{ .to = &slice } },
        .{ .@"struct" = &.{ .type_id = 1, .fields = &.{slice} } },
    };
    for (types) |ty| {
        const gid = try refinements.appendEntity(try tag.typeToRefinement(ty, &refinements));
        tag.splatInitInternedValue(&refinements, gid, ty);
        const slice_gid = switch (refinements.at(gid).*) {
            .pointer => |p| p.info.to,
            .optional => |o| o.to,
            .@"struct" => |s| s.fields[0],
            else => unreachable, // only the types above
        };
        const elements = refinements.at(refinements.at(slice_gid).pointer.info.to);
        try std.testing.expect(elements.scalar.analyte.memory_safety.? == .interned);
    }
}

test "the payload that a constant null doesn't have stays unassigned" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const ty: tag.Type = .{ .null = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } };
    const gid = try refinements.appendEntity(try tag.typeToRefinement(ty, &refinements));
    tag.splatInitInternedValue(&refinements, gid, ty);

    const payload = refinements.at(refinements.at(gid).optional.to);
    try std.testing.expect(refinements.at(payload.pointer.info.to).scalar.analyte.memory_safety.? == .placeholder);
}

const byte_slice: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
const empty_byte_slice: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } }, .empty = true } };

/// Slots of the tests below: %0 allocator, %1 variable of type []u8, the others are free to use.
fn initSliceVariable(state: State) !void {
    state.results[0].refinement = try state.refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = byte_slice } });
}

fn storeConstant(state: State, index: usize, ty: tag.Type) !void {
    try Inst.apply(state, index, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 1000, .ty = ty } } } });
}

fn freeInst(state: State, index: usize, inst: usize) !void {
    try Inst.call(state, index, null, .{ .void = {} }, &.{ .{ .inst = 0 }, .{ .inst = inst } }, "std.mem.Allocator.free");
}

test "free accepts a constant slice only if it is empty" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [8]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);

    try storeConstant(state, 2, empty_byte_slice);
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try freeInst(state, 4, 3);

    try storeConstant(state, 5, byte_slice);
    try Inst.apply(state, 6, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try std.testing.expectError(error.FreeGlobalMemory, freeInst(state, 7, 6));
}

test "slicing an empty slice keeps it empty" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [7]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);

    try storeConstant(state, 2, empty_byte_slice);
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 4, .{ .slice_ptr = .{ .slice = 3 } });
    try Inst.apply(state, 5, .{ .slice = .{ .ptr = .{ .inst = 4 }, .ty = byte_slice } });
    try std.testing.expect(refinements.at(results[5].refinement.?).pointer.info.empty);
}

test "storing a constant slice leaves what the variable pointed to alone" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [6]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);

    const old_slice = try appendAllocatedSlice(&ctx, &refinements, results[0].refinement.?, 100);
    results[2].refinement = old_slice;
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 2 } } });
    try storeConstant(state, 4, empty_byte_slice);

    const old_region = refinements.at(refinements.at(old_slice).pointer.info.to);
    try std.testing.expectEqual(.allocated, std.meta.activeTag(old_region.scalar.analyte.memory_safety.?));
    try freeInst(state, 5, 2);
}

test "realloc of an empty constant slice allocates" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [5]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);

    try storeConstant(state, 2, empty_byte_slice);
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try Inst.call(state, 4, null, .{ .errorunion = .{ .to = &byte_slice } }, &.{ .{ .inst = 0 }, .{ .inst = 3 } }, "std.mem.Allocator.realloc");

    const new_slice = refinements.at(refinements.at(results[4].refinement.?).errorunion.to).pointer;
    try std.testing.expect(!new_slice.info.empty);
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(new_slice.info.to).scalar.analyte.memory_safety.?));
}

fn storeEmptyInBranch(state: State) !void {
    try storeConstant(state, 2, empty_byte_slice);
}

fn storeLiteralInBranch(state: State) !void {
    try storeConstant(state, 2, byte_slice);
}

fn freeAfterBranches(comptime then_fn: fn (State) anyerror!void, comptime else_fn: fn (State) anyerror!void) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [8]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);
    try Inst.cond_br(state, 3, then_fn, else_fn);
    try Inst.apply(state, 4, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try freeInst(state, 5, 4);
}

fn storeAllocationInBranch(state: State) !void {
    state.results[6].refinement = try appendAllocatedSlice(state.ctx, state.refinements, state.results[0].refinement.?, 100);
    try Inst.apply(state, 7, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 6 } } });
}

test "a slice keeps the allocation of one branch and the empty constant of the other" {
    try freeAfterBranches(storeAllocationInBranch, storeEmptyInBranch);
    try freeAfterBranches(storeEmptyInBranch, storeAllocationInBranch);
}

test "a slice is only empty after branches if it is empty on all of them" {
    try freeAfterBranches(storeEmptyInBranch, storeEmptyInBranch);
    try std.testing.expectError(error.FreeGlobalMemory, freeAfterBranches(storeEmptyInBranch, storeLiteralInBranch));
    try std.testing.expectError(error.FreeGlobalMemory, freeAfterBranches(storeLiteralInBranch, storeEmptyInBranch));
}

test "memcpy and memmove leave the destination where it is" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [7]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);
    try storeConstant(state, 2, byte_slice);
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    const dest_gid = try appendAllocatedSlice(&ctx, &refinements, results[0].refinement.?, 100);
    results[4].refinement = dest_gid;

    try Inst.apply(state, 5, .{ .memcpy = .{ .dest = .{ .inst = 4 }, .src = .{ .inst = 3 } } });
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(refinements.at(dest_gid).pointer.info.to).scalar.analyte.memory_safety.?));
    try Inst.apply(state, 6, .{ .memmove = .{ .dest = .{ .inst = 4 }, .src = .{ .inst = 3 } } });
    try std.testing.expectEqual(.allocated, std.meta.activeTag(refinements.at(refinements.at(dest_gid).pointer.info.to).scalar.analyte.memory_safety.?));
}

test "free accepts an empty constant slice that was returned in an error union" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [5]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    results[0].refinement = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });

    inline for (.{ empty_byte_slice, byte_slice }, 0..) |slice_type, i| {
        const union_type: tag.Type = .{ .errorunion = .{ .to = &slice_type } };
        const gid = try refinements.appendEntity(try tag.typeToRefinement(union_type, &refinements));
        tag.splatInitInternedValue(&refinements, gid, union_type);
        results[1 + i].refinement = refinements.at(gid).errorunion.to;
    }
    try freeInst(state, 3, 1);
    try std.testing.expectError(error.FreeGlobalMemory, freeInst(state, 4, 2));
}

const global_ip = 2000;

fn storeGlobal(state: State, index: usize, src: tag.Src) !void {
    try Inst.apply(state, index, .{ .store = .{ .ptr = .{ .interned = .{ .ip_idx = global_ip, .ty = .{ .pointer = .{ .to = &byte_slice } } } }, .src = src } });
}

fn storeLiteralInGlobal(state: State) !void {
    try storeGlobal(state, 2, .{ .interned = .{ .ip_idx = 1000, .ty = byte_slice } });
}

fn storeAllocationInGlobal(state: State) !void {
    state.results[6].refinement = try appendAllocatedSlice(state.ctx, state.refinements, state.results[0].refinement.?, 100);
    try storeGlobal(state, 7, .{ .inst = 6 });
}

fn storeOtherAllocationInGlobal(state: State) !void {
    state.results[8].refinement = try appendAllocatedSlice(state.ctx, state.refinements, state.results[0].refinement.?, 100);
    try storeGlobal(state, 9, .{ .inst = 8 });
}

fn storeNothing(_: State) !void {}

/// A global of type []u8 that starts as &.{}
fn addGlobal(ctx: *Context, refinements: *Refinements) !void {
    const slot_gid = try refinements.appendEntity(try tag.typeToRefinement(empty_byte_slice, refinements));
    tag.splatInitGlobalTargets(refinements, slot_gid, empty_byte_slice);
    const global_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = slot_gid } } });
    tag.splatInitGlobal(refinements, global_gid, slot_gid, ctx, false, false, .{ .file = "test.zig", .line = 1, .column = 1 }, null);
    try refinements.global_map.put(global_ip, global_gid);
    refinements.global_cutoff = @intCast(refinements.list.items.len);
}

/// Frees the global after one of the functions ran.
fn freeGlobalAfterBranches(comptime then_fn: fn (State) anyerror!void, comptime else_fn: fn (State) anyerror!void) !void {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try addGlobal(&ctx, &refinements);

    var results: [10]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try initSliceVariable(state);
    try Inst.cond_br(state, 3, then_fn, else_fn);
    try Inst.apply(state, 4, .{ .load = .{ .ptr = .{ .interned = .{ .ip_idx = global_ip, .ty = .{ .pointer = .{ .to = &byte_slice } } } } } });
    try freeInst(state, 5, 4);
}

test "stores to a global in a branch survive the merge" {
    try freeGlobalAfterBranches(storeNothing, storeNothing);
    try std.testing.expectError(error.FreeGlobalMemory, freeGlobalAfterBranches(storeLiteralInGlobal, storeNothing));
    try std.testing.expectError(error.FreeGlobalMemory, freeGlobalAfterBranches(storeNothing, storeLiteralInGlobal));
}

test "free accepts an allocation that branches stored in a global" {
    try freeGlobalAfterBranches(storeAllocationInGlobal, storeNothing);
    try freeGlobalAfterBranches(storeAllocationInGlobal, storeOtherAllocationInGlobal);
}

/// Like storeAllocationInGlobal, but the allocation gets the GID that the constant gets in storeLiteralInGlobal.
fn storeAllocationAtLiteralGid(state: State) !void {
    _ = try state.refinements.appendEntity(.{ .void = {} });
    try storeAllocationInGlobal(state);
}

const error_or_void: tag.Type = .{ .errorunion = .{ .to = &.{ .void = {} } } };

/// What a function leaves in the global if it returns from blocks after either of the stores.
fn mergedGlobal(
    comptime first_store: fn (State) anyerror!void,
    first_is_error: bool,
    comptime second_store: fn (State) anyerror!void,
) !std.meta.Tag(Refinements.Refinement) {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    try addGlobal(&ctx, &refinements);
    const return_gid = try refinements.appendEntity(try tag.typeToRefinement(error_or_void, &refinements));
    tag.splatInitCallReturnSlot(&refinements, return_gid, &ctx);

    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer Inst.freeEarlyReturns(&early_returns, ctx.allocator);
    var results: [12]Inst = @splat(.{});
    var state = testState(&ctx, &results, &refinements);
    results[0].refinement = try refinements.appendEntity(.{ .allocator = .{ .type_id = 100 } });
    state.return_gid = return_gid;
    state.early_returns = &early_returns;
    state.base_gid = @intCast(refinements.list.items.len);

    // Each path starts from the same table, as after a branch
    var first_table = try refinements.clone(ctx.allocator);
    defer first_table.deinit();
    var first_results: [12]Inst = results;
    var first_state = state;
    first_state.refinements = &first_table;
    first_state.results = &first_results;
    var second_table = try refinements.clone(ctx.allocator);
    defer second_table.deinit();
    var second_results: [12]Inst = results;
    var second_state = state;
    second_state.refinements = &second_table;
    second_state.results = &second_results;
    const return_src: tag.Src = .{ .interned = .{ .ip_idx = 3000, .ty = error_or_void } };
    try first_store(first_state);
    try Inst.apply(first_state, 10, .{ .ret_safe = .{ .src = return_src, .is_error = first_is_error } });
    try second_store(second_state);
    try Inst.apply(second_state, 11, .{ .ret_safe = .{ .src = return_src } });
    try Inst.mergeEarlyReturns(state);

    const slot_gid = refinements.at(refinements.getGlobal(global_ip).?).pointer.info.to;
    return std.meta.activeTag(refinements.at(slot_gid).*);
}

test "returning paths keep different targets of a global apart" {
    try std.testing.expectEqual(.pointer_union, try mergedGlobal(storeLiteralInGlobal, false, storeAllocationAtLiteralGid));
    try std.testing.expectEqual(.pointer_union, try mergedGlobal(storeAllocationAtLiteralGid, false, storeLiteralInGlobal));
}

test "a path that returns an error doesn't decide what a global holds after success" {
    try std.testing.expectEqual(.pointer, try mergedGlobal(storeLiteralInGlobal, true, storeAllocationInGlobal));
}

test "only a pointer that kept its value on the path that frees is dangling" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const allocation: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .root_gid = null, .allocator_gid = 0, .type_id = 0 } };
    const old = try refinements.appendEntity(.{ .scalar = .{} });
    const new = try refinements.appendEntity(.{ .scalar = .{} });
    for ([_]Gid{ old, new }) |gid| refinements.at(gid).scalar.analyte.memory_safety = allocation;
    const kept = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old } } });
    const replaced = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old } } });

    var frees = try refinements.clone(allocator);
    defer frees.deinit();
    frees.at(old).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    frees.at(replaced).pointer.info.to = new;
    var keeps = try refinements.clone(allocator);
    defer keeps.deinit();

    var no_results = [_]Inst{};
    const branches = [_]?State{
        .{ .ctx = &ctx, .results = &no_results, .refinements = &frees, .return_gid = 0 },
        .{ .ctx = &ctx, .results = &no_results, .refinements = &keeps, .return_gid = 0 },
    };

    // If the branches made the entities, the same number can be another allocation
    ctx.merge_base_len = 0;
    try MemorySafety.merge(&ctx, .cond_br, &refinements, kept, &branches, &.{ kept, kept });
    try std.testing.expect(!refinements.at(kept).pointer.info.dangling);

    ctx.merge_base_len = null;
    for ([_]Gid{ kept, replaced }) |gid| {
        try MemorySafety.merge(&ctx, .cond_br, &refinements, gid, &branches, &.{ gid, gid });
    }
    try std.testing.expect(refinements.at(kept).pointer.info.dangling);
    try std.testing.expect(!refinements.at(replaced).pointer.info.dangling);
    try std.testing.expect(refinements.at(old).scalar.analyte.memory_safety.?.allocated.freed == null);
    try std.testing.expect(refinements.at(old).scalar.analyte.memory_safety.?.allocated.partly_freed != null);
}

test "store reports a write to freed memory" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const target = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = allocator_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });

    const params: tag.Store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } } };
    try MemorySafety.store(state, 1, params);
    refinements.at(target).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    try std.testing.expectError(error.UseAfterFree, MemorySafety.store(state, 1, params));
}

test "an allocation doesn't exist where the optional that holds it is null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const target = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = allocator_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } });
    const payload = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    const loaded = try refinements.appendEntity(.{ .optional = .{ .to = payload, .analyte = .{ .null_safety = .{ .null = ctx.meta } } } });

    var frees = try refinements.clone(std.testing.allocator);
    defer frees.deinit();
    frees.at(target).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    var is_null = try refinements.clone(std.testing.allocator);
    defer is_null.deinit();

    // A variable of its own holds the allocation too, so it does exist there
    const other = try is_null.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    var held = [_]Inst{ .{ .refinement = loaded }, .{ .refinement = other } };
    var only_optional = [_]Inst{.{ .refinement = loaded }};
    for ([_][]Inst{ &held, &only_optional }, [_]bool{ false, true }) |results, is_freed| {
        const branches = [_]?State{ testState(&ctx, &only_optional, &frees), testState(&ctx, results, &is_null) };
        try MemorySafety.merge(&ctx, .cond_br, &refinements, target, &branches, &.{ target, target });
        try std.testing.expectEqual(is_freed, refinements.at(target).scalar.analyte.memory_safety.?.allocated.freed != null);
    }
}

test "merging early returns ignores locals that a path didn't have" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const target = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = allocator_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } });
    const payload = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    _ = try refinements.appendEntity(.{ .optional = .{ .to = payload, .analyte = .{ .null_safety = .{ .null = ctx.meta } } } });
    ctx.merge_base_len = @intCast(refinements.list.items.len);

    var frees = try refinements.clone(std.testing.allocator);
    defer frees.deinit();
    frees.at(target).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    var is_null = try refinements.clone(std.testing.allocator);
    defer is_null.deinit();

    // The results are those at the end of the function, which has a local that neither path has
    const local = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    var results = [_]Inst{.{ .refinement = local }};
    const branches = [_]?State{ testState(&ctx, &results, &frees), testState(&ctx, &results, &is_null) };
    try MemorySafety.merge(&ctx, .early_return, &refinements, target, &branches, &.{ target, target });
    try std.testing.expect(refinements.at(target).scalar.analyte.memory_safety.?.allocated.freed != null);
}

test "aggregate_init gives a field that can point to one of two values a state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    var regions: [2]Gid = undefined;
    const union_gid = try appendRegionUnion(&refinements, &regions, .{ stack, stack });
    refinements.at(union_gid).pointer_union.analyte.memory_safety = stack;

    var results: [2]Inst = @splat(.{});
    results[0].refinement = union_gid;
    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 1, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } }} } },
        .elements = &.{.{ .inst = 0 }},
    } });
    const field_gid = refinements.at(results[1].refinement.?).@"struct".fields[0];
    try std.testing.expect(refinements.at(field_gid).pointer_union.analyte.memory_safety.? == .stack);
}

test "a field has the same origin as its struct" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const origin = ctx.captureTrace();
    const stack: MemorySafety = .{ .stack = .{ .trace = origin, .root_gid = null } };
    const field_gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = stack } } });
    const fields = try std.testing.allocator.dupe(Gid, &.{field_gid});
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 100, .analyte = .{ .memory_safety = stack } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = struct_gid } } });
    const state = testState(&ctx, &results, &refinements);
    ctx.meta.function = "callee"; // gets the address of a field of its caller's struct
    try Inst.apply(state, 1, .{ .struct_field_ptr = .{ .base = .{ .inst = 0 }, .field_index = 0, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } } } });
    const trace = refinements.at(field_gid).scalar.analyte.memory_safety.?.stack.trace;
    try std.testing.expectEqualStrings(Context.traceLeaf(origin).?.function, Context.traceLeaf(trace).?.function);
}

test "a list that is never freed is found in its variable" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    const allocated: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = allocator_gid, .type_id = 7, .root_gid = null } };
    var freed = allocated;
    freed.allocated.freed = .{ .trace = ctx.captureTrace(), .name_at_free = null };

    // Empty, or allocated by a branch or a called function
    for ([_]MemorySafety{ allocated, freed }, [_]bool{ true, false }) |state, is_leak| {
        var regions: [2]Gid = undefined;
        const items_gid = try appendRegionUnion(&refinements, &regions, .{ .{ .interned = ctx.meta }, state });
        refinements.at(items_gid).pointer_union.analyte.memory_safety = stack;
        const fields = try std.testing.allocator.dupe(Gid, &.{items_gid});
        const list_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 100, .analyte = .{ .memory_safety = stack } } });
        const variable_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = list_gid }, .analyte = .{ .memory_safety = stack } } });
        const return_gid = try refinements.appendEntity(.void);

        var results: [1]Inst = .{.{ .refinement = variable_gid, .inst_tag = .{ .alloc = .{ .ty = .{ .scalar = .{} } } } }};
        const result = MemorySafety.onFinish(&results, &ctx, &refinements, return_gid, false);
        if (is_leak) try std.testing.expectError(error.MemoryLeak, result) else try result;
    }
}

test "a value that can't occur doesn't keep the others from being freed" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    // Like a slice after a remap of an empty one, which only works in theory, or an allocation
    var regions: [2]Gid = undefined;
    const slice_gid = try appendRegionUnion(&refinements, &regions, .{ .{ .error_stub = {} }, .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = allocator_gid,
        .type_id = 7,
        .root_gid = null,
    } } });
    var results: [3]Inst = @splat(.{});
    results[0].refinement = allocator_gid;
    results[1].refinement = slice_gid;
    const state = testState(&ctx, &results, &refinements);
    _ = try MemorySafety.call(state, 2, .{ .void = {} }, &.{ .{ .inst = 0 }, .{ .inst = 1 } }, "mem.Allocator.free");
    try std.testing.expect(refinements.at(regions[1]).scalar.analyte.memory_safety.?.allocated.freed != null);
    try std.testing.expect(refinements.at(regions[0]).scalar.analyte.memory_safety.? == .error_stub);
}

test "a slice doesn't hold freed memory anymore after its length is set to 0" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const stack: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    const live: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = allocator_gid, .type_id = 7, .root_gid = null } };
    var freed = live;
    freed.allocated.freed = .{ .trace = ctx.captureTrace(), .name_at_free = null };
    const scalar: tag.Type = .{ .scalar = .{} };

    for ([_]MemorySafety{ freed, freed, live }, [_]i64{ 0, 2, 0 }, [_]bool{ true, false, false }) |memory, length, is_released| {
        const region_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = memory } } });
        const slice_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid }, .analyte = .{ .memory_safety = stack } } });
        var results: [3]Inst = @splat(.{});
        results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = slice_gid }, .analyte = .{ .memory_safety = stack } } });
        const state = testState(&ctx, &results, &refinements);
        try Inst.apply(state, 1, .{ .ptr_slice_len_ptr = .{ .src = .{ .inst = 0 }, .ty = .{ .pointer = .{ .to = &scalar } } } });
        try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = scalar, .value = length } } } });
        const info = refinements.at(slice_gid).pointer.info;
        try std.testing.expectEqual(is_released, info.empty);
        try std.testing.expectEqual(is_released, info.to != region_gid);
        // Other pointers to the memory still find out that it was freed
        try std.testing.expect((refinements.at(region_gid).scalar.analyte.memory_safety.?.allocated.freed != null) == (memory.allocated.freed != null));
    }
}

test "the next run of a loop over a slice uses another element" {
    var ctx, var before = initTest();
    defer ctx.deinit();
    defer before.deinit();
    const allocator_gid = try before.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    const live: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = allocator_gid, .type_id = 7, .root_gid = null } };
    var freed = live;
    freed.allocated.freed = .{ .trace = ctx.captureTrace(), .name_at_free = null };

    // A slice of pointers, and memory that isn't in it
    const item_gid = try before.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = live } } });
    const other_gid = try before.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = live } } });
    const element_gid = try before.appendEntity(.{ .pointer = .{ .info = .{ .to = item_gid, .multiplicity = .region }, .analyte = .{ .memory_safety = live } } });
    const slice_gid = try before.appendEntity(.{ .pointer = .{ .info = .{ .to = element_gid } } });

    var after = try before.clone(std.testing.allocator);
    defer after.deinit();
    after.at(item_gid).scalar.analyte.memory_safety = freed;
    after.at(other_gid).scalar.analyte.memory_safety = freed;
    try MemorySafety.next_element(&before, &after, slice_gid);
    try std.testing.expect(after.at(item_gid).scalar.analyte.memory_safety.?.allocated.freed == null);
    try std.testing.expect(after.at(other_gid).scalar.analyte.memory_safety.?.allocated.freed != null);

    // If the loop freed the slice itself, there is no other element
    after.at(item_gid).scalar.analyte.memory_safety = freed;
    after.at(element_gid).pointer.analyte.memory_safety = freed;
    try MemorySafety.next_element(&before, &after, slice_gid);
    try std.testing.expect(after.at(item_gid).scalar.analyte.memory_safety.?.allocated.freed != null);
}

test "an element of a slice that can be empty comes from the other slices it can be" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    const interned: MemorySafety = .{ .interned = ctx.meta };
    const live: MemorySafety = .{ .allocated = .{ .trace = ctx.captureTrace(), .allocator_gid = allocator_gid, .type_id = 7, .root_gid = null } };

    // An empty constant, and two allocations that hold pointers to different memory
    var items: [3]Gid = undefined;
    var slices: [3]Refinements.Refinement.PointerInfo = undefined;
    for (&items, &slices, [_]MemorySafety{ interned, live, live }, 0..) |*item, *slice, memory, i| {
        item.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = memory, .undefined_safety = .{ .defined = {} } } } });
        const element_gid = try refinements.appendEntity(.{ .pointer = .{
            .info = .{ .to = item.*, .multiplicity = .region },
            .analyte = .{ .memory_safety = memory, .undefined_safety = .{ .defined = {} } },
        } });
        slice.* = .{ .to = element_gid, .multiplicity = .region, .empty = i == 0 };
    }
    const members = try std.testing.allocator.dupe(Refinements.Refinement.PointerInfo, &slices);
    var results: [2]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .members = members,
        .analyte = .{ .memory_safety = live, .undefined_safety = .{ .defined = {} } },
    } });
    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 1, .{ .slice_elem_val = .{ .base = .{ .inst = 0 } } });
    const value = refinements.at(results[1].refinement.?).pointer_union.members;
    try std.testing.expectEqual(2, value.len);
    try std.testing.expectEqual(items[1], value[0].to);
    try std.testing.expectEqual(items[2], value[1].to);
}
