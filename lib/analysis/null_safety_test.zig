const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const tag = @import("../tag.zig");
const Gid = Refinements.Gid;
const NullState = @import("null_safety.zig").NullSafety;
const test_meta: @import("../core.zig").Meta = .{ .function = "test_func", .file = "test.zig", .line = 1 };

var test_buf: [4096]u8 = undefined;
var test_discarding = std.Io.Writer.Discarding.init(&test_buf);

fn initTest() struct { Context, Refinements } {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator, &test_discarding.writer);
    ctx.meta.function = "test_func";
    return .{ ctx, Refinements.init(allocator) };
}

fn testState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
        .restrict = .null_safety,
    };
}

test "is_non_null does not modify analyte" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional refinement with no null_safety set
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = 0 } });

    var results: [2]Inst = @splat(.{ .refinement = opt_gid });
    const state = testState(&ctx, &results, &refinements);

    // is_non_null is a pure operation - does nothing to the analyte
    try Inst.apply(state, 1, .{ .is_non_null = .{ .src = .{ .inst = 0 } } });

    // null_safety should still be null (unset)
    try std.testing.expect(refinements.at(opt_gid).optional.analyte.null_safety == null);
}

test "is_null does not modify analyte" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional refinement with no null_safety set
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = 0 } });

    var results: [2]Inst = @splat(.{ .refinement = opt_gid });
    const state = testState(&ctx, &results, &refinements);

    // is_null is a pure operation - does nothing to the analyte
    try Inst.apply(state, 1, .{ .is_null = .{ .src = .{ .inst = 0 } } });

    // null_safety should still be null (unset)
    try std.testing.expect(refinements.at(opt_gid).optional.analyte.null_safety == null);
}

test "cond_br sets non_null on true branch after is_non_null check" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with no null_safety set (unchecked)
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = 0 } });

    // Set up results: inst 0 = optional, inst 1 = is_non_null check
    var results: [3]Inst = @splat(.{});
    results[0].refinement = opt_gid;
    results[1].inst_tag = .{ .is_non_null = .{ .src = .{ .inst = 0 } } };
    const state = testState(&ctx, &results, &refinements);

    // cond_br on true branch (branch=true) should set to non_null
    try Inst.apply(state, 2, .{ .cond_br = .{ .condition_idx = 1, .branch = true } });

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .non_null);
}

test "cond_br sets null on false branch after is_non_null check" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with no null_safety set (unchecked)
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = 0 } });

    // Set up results: inst 0 = optional, inst 1 = is_non_null check
    var results: [3]Inst = @splat(.{});
    results[0].refinement = opt_gid;
    results[1].inst_tag = .{ .is_non_null = .{ .src = .{ .inst = 0 } } };
    const state = testState(&ctx, &results, &refinements);

    // cond_br on false branch (branch=false) should set to null
    try Inst.apply(state, 2, .{ .cond_br = .{ .condition_idx = 1, .branch = false } });

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .null);
}

test "cond_br narrows struct_field_val source field" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const field_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .unknown = {} } },
        .to = inner_gid,
    } });
    const fields = try std.testing.allocator.alloc(Gid, 1);
    fields[0] = field_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 1,
        .fields = fields,
    } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = struct_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .struct_field_val = .{
        .operand = 0,
        .field_index = 0,
        .ty = .{ .optional = .{ .to = &.{ .scalar = .{} } } },
    } });
    try Inst.apply(state, 2, .{ .is_null = .{ .src = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .cond_br = .{ .condition_idx = 2, .branch = false } });

    const copied_ns = refinements.at(results[1].refinement.?).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.non_null, std.meta.activeTag(copied_ns));

    const field_ns = refinements.at(field_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.non_null, std.meta.activeTag(field_ns));
}

test "cond_br narrows prior struct store copy of checked field" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const field_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .unknown = {} } },
        .to = inner_gid,
    } });
    const fields = try std.testing.allocator.alloc(Gid, 1);
    fields[0] = field_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 1,
        .fields = fields,
    } });

    var results: [6]Inst = @splat(.{});
    results[0].refinement = struct_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .@"struct" = &.{ .type_id = 1, .fields = &.{.{ .optional = .{ .to = &.{ .scalar = .{} } } }} } } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 0 } } });
    const copied_struct_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    const copied_field_gid = refinements.at(copied_struct_gid).@"struct".fields[0];

    try Inst.apply(state, 3, .{ .struct_field_val = .{
        .operand = 0,
        .field_index = 0,
        .ty = .{ .optional = .{ .to = &.{ .scalar = .{} } } },
    } });
    try Inst.apply(state, 4, .{ .is_null = .{ .src = .{ .inst = 3 } } });
    try Inst.apply(state, 5, .{ .cond_br = .{ .condition_idx = 4, .branch = false } });

    const copied_field_ns = refinements.at(copied_field_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.non_null, std.meta.activeTag(copied_field_ns));
}

test "cond_br propagates already known struct field state to prior copy" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const field_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .non_null = ctx.meta } },
        .to = inner_gid,
    } });
    const fields = try std.testing.allocator.alloc(Gid, 1);
    fields[0] = field_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .type_id = 1,
        .fields = fields,
    } });

    var results: [6]Inst = @splat(.{});
    results[0].refinement = struct_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .@"struct" = &.{ .type_id = 1, .fields = &.{.{ .optional = .{ .to = &.{ .scalar = .{} } } }} } } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 0 } } });
    const copied_struct_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    const copied_field_gid = refinements.at(copied_struct_gid).@"struct".fields[0];
    refinements.at(copied_field_gid).optional.analyte.null_safety = .{ .unknown = {} };

    try Inst.apply(state, 3, .{ .struct_field_val = .{
        .operand = 0,
        .field_index = 0,
        .ty = .{ .optional = .{ .to = &.{ .scalar = .{} } } },
    } });
    try Inst.apply(state, 4, .{ .is_null = .{ .src = .{ .inst = 3 } } });
    try Inst.apply(state, 5, .{ .cond_br = .{ .condition_idx = 4, .branch = false } });

    const copied_field_ns = refinements.at(copied_field_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.non_null, std.meta.activeTag(copied_field_ns));
}

test "hashmap_header marks metadata non_null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const metadata_payload_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = try refinements.appendEntity(.{ .scalar = .{} }) } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .unknown = {} } },
        .to = metadata_payload_gid,
    } });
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

    try Inst.apply(state, 1, .{ .hashmap_header = .{
        .self = .{ .inst = 0 },
        .ty = .{ .pointer = .{ .to = &.{ .@"struct" = &.{ .type_id = 101, .fields = &.{.{ .scalar = .{} }} } } } },
    } });

    const ns = refinements.at(metadata_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.non_null, std.meta.activeTag(ns));
}

test "optional_payload errors on unchecked unwrap" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with NO null_safety set (unchecked)
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });

    var results: [2]Inst = @splat(.{ .refinement = opt_gid });
    const state = testState(&ctx, &results, &refinements);

    // optional_payload should error on unchecked optional
    const result = Inst.apply(state, 1, .{ .optional_payload = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectError(error.UncheckedOptionalUnwrap, result);
}

test "optional_payload errors on known null unwrap" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with null_safety set to .@"null"
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .null = .{ .function = "", .file = "test.zig", .line = 1, .column = 1 } } },
        .to = inner_gid,
    } });

    var results: [2]Inst = @splat(.{ .refinement = opt_gid });
    const state = testState(&ctx, &results, &refinements);

    // optional_payload should error on known null
    const result = Inst.apply(state, 1, .{ .optional_payload = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectError(error.NullUnwrap, result);
}

test "optional_payload succeeds on checked non_null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with null_safety set to .non_null
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .non_null = .{ .function = "", .file = "test.zig", .line = 1, .column = 1 } } },
        .to = inner_gid,
    } });

    var results: [2]Inst = @splat(.{ .refinement = opt_gid });
    const state = testState(&ctx, &results, &refinements);

    // optional_payload should succeed on checked non_null
    try Inst.apply(state, 1, .{ .optional_payload = .{ .src = .{ .inst = 0 } } });

    // Result should be a value-copy of the inner entity
    try std.testing.expect(results[1].refinement.? != inner_gid);
}

test "store to optional with null sets null state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a pointer to an optional
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = opt_gid } } });

    var results: [2]Inst = @splat(.{ .refinement = ptr_gid });
    const state = testState(&ctx, &results, &refinements);

    // Store null to the optional
    const scalar_type: tag.Type = .{ .scalar = .{} };
    const null_type: tag.Type = .{ .null = .{ .to = &scalar_type } };
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = null_type } } } });

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .null);
}

test "store to optional with value sets non_null state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a pointer to an optional
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = opt_gid } } });

    var results: [2]Inst = @splat(.{ .refinement = ptr_gid });
    const state = testState(&ctx, &results, &refinements);

    // Store a runtime value to the optional
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .non_null);
}

test "store interned struct with null optional field sets field null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const struct_ty: tag.Type = .{ .@"struct" = &.{
        .type_id = 1,
        .fields = &.{.{ .null = .{ .to = &.{ .scalar = .{} } } }},
    } };
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .@"struct" = &.{
        .type_id = 1,
        .fields = &.{.{ .optional = .{ .to = &.{ .scalar = .{} } } }},
    } } } });
    try Inst.apply(state, 1, .{ .store = .{
        .ptr = .{ .inst = 0 },
        .src = .{ .interned = .{ .ip_idx = 1234, .ty = struct_ty } },
    } });

    const struct_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    const field_gid = refinements.at(struct_gid).@"struct".fields[0];
    const ns = refinements.at(field_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.null, std.meta.activeTag(ns));
}

test "init_global sets null state on optional" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const NullSafety = @import("null_safety.zig").NullSafety;

    // Create an optional (pointee)
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });
    // Create pointer to the optional (ptr_gid)
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = opt_gid } } });

    // Initialize as null global
    const loc = tag.GlobalLocation{ .file = "test.zig", .line = 1, .column = 1 };
    NullSafety.init_global(&refinements, ptr_gid, opt_gid, &ctx, false, true, loc, null);

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .null);
    try std.testing.expectEqualStrings("test.zig", ns.null.file);
}

test "init_global sets non_null state on optional" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const NullSafety = @import("null_safety.zig").NullSafety;

    // Create an optional (pointee)
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });
    // Create pointer to the optional
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = opt_gid } } });

    // Initialize as non-null global (is_null_opt = false)
    const loc = tag.GlobalLocation{ .file = "test.zig", .line = 1, .column = 1 };
    NullSafety.init_global(&refinements, ptr_gid, opt_gid, &ctx, false, false, loc, null);

    const ns = refinements.at(opt_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .non_null);
}

test "valueCopy preserves null_safety on optional" {
    const allocator = std.testing.allocator;

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // Create an inner scalar first
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });

    // Create an optional with null_safety set to .@"null"
    const opt_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .null = .{ .function = "", .file = "test.zig", .line = 1, .column = 1 } } },
        .to = inner_gid,
    } });

    // Copy it
    const copy_gid = try refinements.valueCopy(opt_gid);

    // Verify the copy has the same null_safety
    const ns = refinements.at(copy_gid).optional.analyte.null_safety.?;
    try std.testing.expect(ns == .null);
    try std.testing.expectEqualStrings("test.zig", ns.null.file);
}

test "call is no-op for null_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // null_safety.call returns false (no intercepts)
    const intercepted = try Inst.splatCall(state, 0, .{ .void = {} }, &.{}, "any.function");
    try std.testing.expect(intercepted == false);
}

test "call intercepts HashMapUnmanaged.getIndex with unknown optional result" {
    const NullSafetyAnalysis = @import("null_safety.zig").NullSafety;

    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const payload_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const result_gid = try refinements.appendEntity(.{ .optional = .{ .to = payload_gid } });
    results[0].refinement = result_gid;
    tag.splatInit(&refinements, result_gid, &ctx, .runtime);

    const intercepted = try NullSafetyAnalysis.call(
        state,
        0,
        .{ .optional = .{ .to = &.{ .scalar = .{} } } },
        &.{},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).getIndex",
    );

    try std.testing.expect(intercepted);
    const ns = refinements.at(result_gid).optional.analyte.null_safety.?;
    try std.testing.expectEqual(.unknown, std.meta.activeTag(ns));
}

test "call intercepts HashMap capacity-assume lookup helper" {
    const NullSafetyAnalysis = @import("null_safety.zig").NullSafety;

    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    results[0].refinement = try refinements.appendEntity(.{ .void = {} });

    const intercepted = try NullSafetyAnalysis.call(
        state,
        0,
        .{ .void = {} },
        &.{},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).getOrPutAssumeCapacityAdapted",
    );

    try std.testing.expect(intercepted);
}

test "optional_payload succeeds when preceded by is_non_null assertion on same source" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create an optional with NO null_safety set (unchecked)
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{ .to = inner_gid } });

    // Set up results:
    // inst 0 = the optional value
    // inst 1 = is_non_null assertion (Zig's safety check for .?)
    // inst 2 = optional_payload (the actual unwrap)
    var results: [3]Inst = @splat(.{});
    results[0].refinement = opt_gid;
    const state = testState(&ctx, &results, &refinements);

    // Apply is_non_null on inst 0 (this is what Zig generates for .?)
    try Inst.apply(state, 1, .{ .is_non_null = .{ .src = .{ .inst = 0 } } });

    // Now optional_payload should succeed because is_non_null guards it
    // (is_non_null asserts non-null at runtime, so if we get here, it's non-null)
    try Inst.apply(state, 2, .{ .optional_payload = .{ .src = .{ .inst = 0 } } });

    // Result should be a value-copy of the inner entity
    try std.testing.expect(results[2].refinement.? != inner_gid);
}

test "aggregate_init incorporates null_safety from source elements" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create source optionals with known null_safety states
    const inner1 = try refinements.appendEntity(.{ .scalar = .{} });
    const null_opt = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .null = .{ .function = "", .file = "test.zig", .line = 1, .column = 1 } } },
        .to = inner1,
    } });

    const inner2 = try refinements.appendEntity(.{ .scalar = .{} });
    const nonnull_opt = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .non_null = .{ .function = "", .file = "test.zig", .line = 2, .column = 1 } } },
        .to = inner2,
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = null_opt;
    results[1].refinement = nonnull_opt;
    const state = testState(&ctx, &results, &refinements);

    // Create struct with two optional fields using aggregate_init
    const opt_type: tag.Type = .{ .optional = .{ .to = &.{ .scalar = .{} } } };
    const struct_type = tag.Type{ .@"struct" = &.{
        .type_id = 100,
        .fields = &.{ opt_type, opt_type },
    } };
    const elements = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.apply(state, 2, .{ .aggregate_init = .{ .ty = struct_type, .elements = elements } });

    // Check the struct's fields
    const struct_gid = results[2].refinement.?;
    const struct_ref = refinements.at(struct_gid);

    const field0_gid = struct_ref.@"struct".fields[0];
    const field1_gid = struct_ref.@"struct".fields[1];

    // Field 0 should have null state
    const field0_ns = refinements.at(field0_gid).optional.analyte.null_safety.?;
    try std.testing.expect(field0_ns == .null);

    // Field 1 should have non_null state
    const field1_ns = refinements.at(field1_gid).optional.analyte.null_safety.?;
    try std.testing.expect(field1_ns == .non_null);
}

test "aggregate_init marks only the elements that are null in the literal" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const child: tag.Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const opt_type: tag.Type = .{ .optional = .{ .to = &child } };
    try Inst.apply(state, 0, .{ .aggregate_init = .{
        .ty = .{ .array = .{ .len = 2, .to = &opt_type } },
        .elements = &.{
            .{ .interned = .{ .ip_idx = 7, .ty = .{ .null = .{ .to = &child } } } },
            .{ .interned = .{ .ip_idx = 8, .ty = .{ .scalar = .{} } } },
        },
    } });

    const fields = refinements.at(results[0].refinement.?).@"struct".fields;
    try std.testing.expect(refinements.at(fields[0]).optional.analyte.null_safety.? == .null);
    const other = refinements.at(fields[1]).optional.analyte.null_safety;
    try std.testing.expect(other == null or other.? != .null);
}

test "br of an interned null marks the block result null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .br = .{
        .block = 0,
        .src = .{ .interned = .{ .ip_idx = 7, .ty = .{ .null = .{ .to = &.{ .scalar = .{} } } } } },
    } });
    try std.testing.expect(refinements.at(results[0].refinement.?).optional.analyte.null_safety.? == .null);
}

/// An optional whose payload is a defined scalar, in the given state.
fn testOptional(refinements: *Refinements, null_safety: NullState) !Gid {
    const payload = try refinements.appendEntity(.{ .scalar = .{} });
    tag.splatInit(refinements, payload, null, .defined);
    const gid = try refinements.appendEntity(.{ .optional = .{ .to = payload } });
    tag.splatInit(refinements, gid, null, .defined);
    refinements.at(gid).optional.analyte.null_safety = null_safety;
    return gid;
}

fn testPointer(refinements: *Refinements, target: Gid) !Gid {
    const gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    refinements.at(gid).pointer.analyte.undefined_safety = .{ .defined = {} };
    refinements.at(gid).pointer.analyte.memory_safety = .{ .interned = test_meta };
    return gid;
}

fn nullState(refinements: *Refinements, gid: Gid) std.meta.Tag(NullState) {
    return refinements.at(gid).optional.analyte.null_safety.?;
}

test "ret_safe of an interned null marks the return slot null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const slot = try testOptional(&refinements, .{ .unknown = {} });
    var results: [1]Inst = @splat(.{});
    var state = testState(&ctx, &results, &refinements);
    state.return_gid = slot;
    const null_type: tag.Type = .{ .null = .{ .to = &.{ .scalar = .{} } } };
    try Inst.apply(state, 0, .{ .ret_safe = .{ .src = .{ .interned = .{ .ip_idx = 1, .ty = null_type } } } });
    try std.testing.expectEqual(.null, nullState(&refinements, slot));
}

test "store of a pointer leaves the optional it pointed to alone" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const old = try testOptional(&refinements, .{ .non_null = test_meta });
    const new = try testOptional(&refinements, .{ .null = test_meta });
    const slot = try testPointer(&refinements, old);
    var results: [3]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, slot);
    results[1].refinement = try testPointer(&refinements, new);
    try Inst.apply(testState(&ctx, &results, &refinements), 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectEqual(.non_null, nullState(&refinements, old));
}

test "store of a null optional makes the destination null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const dest = try testOptional(&refinements, .{ .non_null = test_meta });
    var results: [3]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, dest);
    results[1].refinement = try testOptional(&refinements, .{ .null = test_meta });
    try Inst.apply(testState(&ctx, &results, &refinements), 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectEqual(.null, nullState(&refinements, dest));
}

test "load of an array element doesn't trust a null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const field = try testOptional(&refinements, .{ .null = test_meta });
    const fields = try std.testing.allocator.dupe(Gid, &.{field});
    const element = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 0, .multiplicity = .region } });
    refinements.at(element).@"struct".analyte.memory_safety = .{ .interned = test_meta };
    var results: [4]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, element);
    results[1].refinement = try testPointer(&refinements, field);
    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 2, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    const loaded = refinements.at(results[2].refinement.?).@"struct".fields[0];
    try std.testing.expectEqual(.unknown, nullState(&refinements, loaded));
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try std.testing.expectEqual(.unknown, nullState(&refinements, results[3].refinement.?));
}

test "load of a single null optional stays null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const o = try testOptional(&refinements, .{ .null = test_meta });
    var results: [2]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, o);
    try Inst.apply(testState(&ctx, &results, &refinements), 1, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    try std.testing.expectEqual(.null, nullState(&refinements, results[1].refinement.?));
}

test "store through a pointer union makes null targets unknown" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const a = try testOptional(&refinements, .{ .null = test_meta });
    const b = try testOptional(&refinements, .{ .non_null = test_meta });
    const members = try std.testing.allocator.dupe(Refinements.Refinement.PointerInfo, &.{ .{ .to = a }, .{ .to = b } });
    var results: [4]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer_union = .{ .members = members } });
    results[1].refinement = try testOptional(&refinements, .{ .non_null = test_meta });
    const state = testState(&ctx, &results, &refinements);
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectEqual(.unknown, nullState(&refinements, a));
    try std.testing.expectEqual(.non_null, nullState(&refinements, b));
    const null_type: tag.Type = .{ .null = .{ .to = &.{ .scalar = .{} } } };
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = null_type } } } });
    try std.testing.expectEqual(.unknown, nullState(&refinements, b));
}

test "atomic store makes null optional pointers unknown" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const scalar = try testOptional(&refinements, .{ .null = test_meta });
    const target = refinements.at(scalar).optional.to;
    const pointer = try refinements.appendEntity(.{ .optional = .{ .to = try testPointer(&refinements, target) } });
    refinements.at(pointer).optional.analyte.null_safety = .{ .null = test_meta };
    var results: [1]Inst = @splat(.{});
    try Inst.apply(testState(&ctx, &results, &refinements), 0, .{ .atomic_store_seq_cst = .{} });
    try std.testing.expectEqual(.unknown, nullState(&refinements, pointer));
    // An optional that isn't a pointer can't be written atomically
    try std.testing.expectEqual(.null, nullState(&refinements, scalar));
}

test "memcpy makes null destinations unknown" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const dest = try testOptional(&refinements, .{ .null = test_meta });
    const src = try testOptional(&refinements, .{ .null = test_meta });
    var results: [3]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, dest);
    results[1].refinement = try testPointer(&refinements, src);
    try Inst.apply(testState(&ctx, &results, &refinements), 2, .{ .memcpy = .{ .dest = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try std.testing.expectEqual(.unknown, nullState(&refinements, dest));
    try std.testing.expectEqual(.null, nullState(&refinements, src));
}

test "extern call makes reachable null optionals unknown" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const o = try testOptional(&refinements, .{ .null = test_meta });
    var results: [2]Inst = @splat(.{});
    results[0].refinement = try testPointer(&refinements, o);
    const state = testState(&ctx, &results, &refinements);
    const args = [_]tag.Src{.{ .inst = 0 }};
    _ = try NullState.call(state, 1, .{ .void = {} }, &args, "some.function");
    try std.testing.expectEqual(.null, nullState(&refinements, o));
    _ = try NullState.call(state, 1, .{ .void = {} }, &args, "(extern)fill");
    try std.testing.expectEqual(.unknown, nullState(&refinements, o));
}

test "merge of a null with a branch that holds the value itself isn't null" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const null_gid = try testOptional(&refinements, .{ .null = test_meta });
    const value_gid = refinements.at(null_gid).optional.to;
    const merged = try testOptional(&refinements, .{ .unknown = {} });
    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try NullState.merge(&ctx, .cond_br, &refinements, merged, &.{ state, state }, &.{ null_gid, value_gid });
    try std.testing.expectEqual(.unknown, nullState(&refinements, merged));
}

const known_null_branches = struct {
    var needs_value_runs: usize = 0;

    fn needsValue(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = 8 } });
        needs_value_runs += 1;
        try Inst.apply(state, 4, .{ .optional_payload = .{ .src = .{ .inst = 7 } } });
    }
    fn continues(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 8 } });
        try br(state, 6);
    }
    fn jumpsToOuterBlock(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 8 } });
        try br(state, 1);
    }
    fn br(state: State, block: usize) !void {
        try Inst.apply(state, 5, .{ .br = .{ .block = block, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .void = {} } } } } });
    }
    fn returns(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 8 } });
        state.branch_returns.?.* = true;
    }
    fn fails(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 8 } });
        try Inst.apply(state, 5, .{ .unreach = .{} });
    }
    fn exits(state: State) anyerror!void {
        try Inst.apply(state, 0, .{ .cond_br = .{ .branch = false, .condition_idx = 8 } });
        // The result of a call that doesn't return
        state.results[4].refinement = try state.refinements.appendEntity(.{ .void = {} });
        try Inst.apply(state, 5, .{ .unreach = .{} });
    }

    fn run(comptime otherwise: fn (State) anyerror!void) !void {
        var ctx, var refinements = initTest();
        defer ctx.deinit();
        defer refinements.deinit();
        needs_value_runs = 0;
        var results: [9]Inst = @splat(.{});
        const state = testState(&ctx, &results, &refinements);
        try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .void = {} } } });
        try Inst.apply(state, 6, .{ .block = .{ .ty = .{ .void = {} } } });
        results[7].refinement = try testOptional(&refinements, .{ .null = test_meta });
        try Inst.apply(state, 8, .{ .is_non_null = .{ .src = .{ .inst = 7 } } });
        tag.splatInit(&refinements, results[8].refinement.?, null, .defined);
        try Inst.cond_br(state, 5, needsValue, otherwise);
    }
};

test "a branch that needs the value of a known null isn't run" {
    try known_null_branches.run(known_null_branches.continues);
    try std.testing.expectEqual(0, known_null_branches.needs_value_runs);
}

test "code after a known null that returns is analyzed as if the value existed" {
    try known_null_branches.run(known_null_branches.returns);
    try std.testing.expectEqual(1, known_null_branches.needs_value_runs);
}

test "code after a known null that jumps past it is analyzed as if the value existed" {
    try known_null_branches.run(known_null_branches.jumpsToOuterBlock);
    try std.testing.expectEqual(1, known_null_branches.needs_value_runs);
}

const null_check = struct {
    /// How the path ends if the optional is in this state and the branch for null is `otherwise`
    fn run(state_before: @import("null_safety.zig").NullSafety, comptime otherwise: fn (State) anyerror!void) !?Inst.PathEnd {
        var ctx, var refinements = initTest();
        defer ctx.deinit();
        defer refinements.deinit();
        known_null_branches.needs_value_runs = 0;
        var results: [9]Inst = @splat(.{});
        const state = testState(&ctx, &results, &refinements);
        try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .void = {} } } });
        try Inst.apply(state, 6, .{ .block = .{ .ty = .{ .void = {} } } });
        results[7].refinement = try testOptional(&refinements, state_before);
        try Inst.apply(state, 8, .{ .is_non_null = .{ .src = .{ .inst = 7 } } });
        tag.splatInit(&refinements, results[8].refinement.?, null, .defined);
        return Inst.null_check_br(state, 5, known_null_branches.needsValue, otherwise);
    }
};

test "a null check ends the path if the null is known" {
    const known: @import("null_safety.zig").NullSafety = .{ .null = test_meta };
    try std.testing.expectEqual(.left, try null_check.run(known, known_null_branches.returns));
    try std.testing.expectEqual(0, known_null_branches.needs_value_runs);
    try std.testing.expectEqual(.jumped, try null_check.run(known, known_null_branches.jumpsToOuterBlock));
    try std.testing.expectEqual(0, known_null_branches.needs_value_runs);
    try std.testing.expectEqual(.left, try null_check.run(known, known_null_branches.exits));
    try std.testing.expectEqual(0, known_null_branches.needs_value_runs);
    try std.testing.expectError(error.NullUnwrap, null_check.run(known, known_null_branches.fails));
}

const ending_branches = struct {
    fn goesOn(_: State) !void {}

    fn ends(state: State) !void {
        Inst.endPath(state, .left);
    }

    /// Another path in the branch goes on
    fn mayExit(state: State) !void {
        try Inst.apply(state, 1, .{ .unreach = .{} });
    }

    fn run(comptime true_fn: fn (State) anyerror!void, comptime false_fn: fn (State) anyerror!void, comptime branch_ends: [2]Inst.BranchEnd) !?Inst.PathEnd {
        var ctx, var refinements = initTest();
        defer ctx.deinit();
        defer refinements.deinit();
        var results: [3]Inst = @splat(.{});
        var state = testState(&ctx, &results, &refinements);
        state.return_gid = try refinements.appendEntity(.{ .scalar = .{} });
        const end = try Inst.ending_cond_br(state, 0, true_fn, false_fn, branch_ends);
        var switch_results: [3]Inst = @splat(.{});
        var switch_state = testState(&ctx, &switch_results, &refinements);
        switch_state.return_gid = state.return_gid;
        try std.testing.expectEqual(end, try Inst.ending_switch_br(switch_state, 0, .{ true_fn, false_fn }, branch_ends));
        return end;
    }
};

test "branches end the path if every branch that can end did" {
    const branches = ending_branches;
    try std.testing.expectEqual(.left, try branches.run(branches.ends, branches.ends, .{ .may_end, .may_end }));
    try std.testing.expectEqual(.left, try branches.run(branches.ends, branches.mayExit, .{ .may_end, .ends }));
    try std.testing.expectEqual(.jumped, try branches.run(branches.goesOn, branches.ends, .{ .goes_on, .may_end }));
    try std.testing.expectEqual(null, try branches.run(branches.ends, branches.goesOn, .{ .may_end, .may_end }));
    try std.testing.expectEqual(null, try branches.run(branches.ends, branches.mayExit, .{ .may_end, .may_end }));
}

test "a function without a reached return doesn't return" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer early_returns.deinit(std.testing.allocator);

    var results: [2]Inst = @splat(.{});
    var state = testState(&ctx, &results, &refinements);
    state.early_returns = &early_returns;
    state.return_gid = try refinements.appendEntity(.{ .scalar = .{} });

    results[0].refinement = try Inst.returnedGid(state);
    try std.testing.expect(Inst.neverReturned(state, 0));
    // Targets of the same function pointer still use the slot
    try std.testing.expect(refinements.at(state.return_gid).* == .scalar);
    try std.testing.expect(Inst.skipsUnreturned(state, 0));
    try std.testing.expectEqual(null, results[0].refinement);

    try early_returns.append(std.testing.allocator, state);
    results[0].refinement = try Inst.returnedGid(state);
    try std.testing.expectEqual(state.return_gid, results[0].refinement.?);
    try std.testing.expect(!Inst.neverReturned(state, 0));
    try std.testing.expect(!Inst.skipsUnreturned(state, 0));
    try std.testing.expectEqual(state.return_gid, results[0].refinement.?);
}

test "a check for a known error ends the path" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    known_null_branches.needs_value_runs = 0;
    var results: [9]Inst = @splat(.{});
    var state = testState(&ctx, &results, &refinements);
    state.restrict = null; // memory_safety knows about the error
    try Inst.apply(state, 6, .{ .block = .{ .ty = .{ .void = {} } } });
    const payload = try refinements.appendEntity(.{ .scalar = .{} });
    tag.splatInit(&refinements, payload, null, .defined);
    results[7].refinement = try refinements.appendEntity(.{ .errorunion = .{ .to = payload } });
    tag.splatInit(&refinements, results[7].refinement.?, null, .defined);
    refinements.at(payload).scalar.analyte.memory_safety = .{ .error_stub = {} };
    try Inst.apply(state, 8, .{ .is_non_err = .{ .src = .{ .inst = 7 } } });
    tag.splatInit(&refinements, results[8].refinement.?, null, .defined);
    try std.testing.expectEqual(.left, try Inst.null_check_br(state, 5, known_null_branches.needsValue, known_null_branches.returns));
    try std.testing.expectEqual(0, known_null_branches.needs_value_runs);
    try std.testing.expectError(error.ErrorUnionUnwrap, Inst.null_check_br(state, 5, known_null_branches.needsValue, known_null_branches.fails));
}

test "a null check doesn't end the path if there can be a value" {
    try std.testing.expectEqual(null, try null_check.run(.{ .unknown = {} }, known_null_branches.returns));
    try std.testing.expectEqual(1, known_null_branches.needs_value_runs);
    try std.testing.expectEqual(null, try null_check.run(.{ .proven_non_null = test_meta }, known_null_branches.returns));
    try std.testing.expectEqual(1, known_null_branches.needs_value_runs);
}

test "a known null that reaches unreachable is reported" {
    try std.testing.expectError(error.NullUnwrap, known_null_branches.run(known_null_branches.fails));
}

test "only optionals proven on every path stay proven" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const NullSafety = @import("null_safety.zig").NullSafety;
    const proven: NullSafety = .{ .proven_non_null = test_meta };
    const Case = struct { other: NullSafety, expected: std.meta.Tag(NullSafety) };
    const cases = [_]Case{
        .{ .other = proven, .expected = .proven_non_null },
        .{ .other = .{ .non_null = test_meta }, .expected = .non_null },
        .{ .other = .{ .null = test_meta }, .expected = .unknown },
        .{ .other = .{ .unknown = {} }, .expected = .unknown },
    };
    for (cases) |case| {
        for ([_][2]NullSafety{ .{ proven, case.other }, .{ case.other, proven } }) |states| {
            const merged = try testOptional(&refinements, .{ .unknown = {} });
            var results: [1]Inst = @splat(.{});
            const state = testState(&ctx, &results, &refinements);
            const branch_gids = [_]?Gid{ try testOptional(&refinements, states[0]), try testOptional(&refinements, states[1]) };
            try NullSafety.merge(&ctx, .cond_br, &refinements, merged, &.{ state, state }, &branch_gids);
            try std.testing.expectEqual(case.expected, nullState(&refinements, merged));
        }
    }
}

test "the branch for null can't run if the optional is proven to hold a value" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    results[1].refinement = try testOptional(&refinements, .{ .proven_non_null = test_meta });
    results[2].inst_tag = .{ .is_non_null = .{ .src = .{ .inst = 1 } } };

    const for_null: tag.CondBr = .{ .branch = false, .condition_idx = 2 };
    try std.testing.expectError(error.BranchCannotRun, Inst.apply(state, 0, .{ .cond_br = for_null }));
    try Inst.apply(state, 0, .{ .cond_br = .{ .branch = true, .condition_idx = 2 } });

    // A check alone doesn't prove anything
    results[1].refinement = try testOptional(&refinements, .{ .non_null = test_meta });
    try Inst.apply(state, 0, .{ .cond_br = for_null });
}

test "aggregate_init of a slice of a tracked array leaves no optional without a state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // The slice points to an array with one element
    const payload_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const element_gid = try refinements.appendEntity(.{ .optional = .{ .analyte = .{ .null_safety = .{ .unknown = {} } }, .to = payload_gid } });
    const elements = try std.testing.allocator.alloc(Gid, 1);
    elements[0] = element_gid;
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .type_id = 0, .fields = elements, .is_array = true } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid } } });
    const state = testState(&ctx, &results, &refinements);
    const element_type: tag.Type = .{ .optional = .{ .to = &.{ .scalar = .{} }, .multiplicity = .region } };
    try Inst.apply(state, 1, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 1, .fields = &.{.{ .pointer = .{ .to = &element_type } }} } },
        .elements = &.{.{ .inst = 0 }},
    } });
    for (refinements.list.items) |ref| {
        if (ref == .optional) try std.testing.expect(ref.optional.analyte.null_safety != null);
    }
}
