const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const tag = @import("../tag.zig");
const Gid = Refinements.Gid;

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
        .restrict = .undefined_safety,
    };
}

fn makeRegion(refinements: *Refinements, gid: Gid) Gid {
    refinements.at(gid).setMultiplicity(.region);
    return gid;
}

fn fullTestState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
    };
}

test "alloc creates pointer with undefined pointee" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc creates a pointer to a scalar
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    // Check pointer was created
    const ptr_gid = results[0].refinement.?;
    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(ptr_gid).*));

    // Check pointee is undefined
    const pointee_gid = refinements.at(ptr_gid).pointer.info.to;
    const undef = refinements.at(pointee_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.undefined, std.meta.activeTag(undef));
}

test "hashmap_header marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const metadata_payload_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } }),
    } } });
    const metadata_gid = try refinements.appendEntity(.{ .optional = .{ .to = metadata_payload_gid } });
    const size_gid = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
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

    const result_gid = results[1].refinement.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(result_gid).pointer.analyte.undefined_safety.?));
    const pointee_gid = refinements.at(result_gid).pointer.info.to;
    const field_gid = refinements.at(pointee_gid).@"struct".fields[0];
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(field_gid).scalar.analyte.undefined_safety.?));
}

test "call intercepts HashMap Metadata predicate and marks result defined" {
    const UndefinedSafetyAnalysis = @import("undefined_safety.zig").UndefinedSafety;

    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const result_gid = try refinements.appendEntity(.{ .scalar = .{} });
    results[0].refinement = result_gid;

    const intercepted = try UndefinedSafetyAnalysis.call(
        state,
        0,
        .{ .scalar = .{} },
        &.{},
        "hash_map.Custom(u32,u32,hash_map.AutoContext(u32),80).Metadata.isUsed",
    );

    try std.testing.expect(intercepted);
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(result_gid).scalar.analyte.undefined_safety.?));
}

test "call intercepts HashMap valueIterator and marks result defined" {
    const UndefinedSafetyAnalysis = @import("undefined_safety.zig").UndefinedSafety;

    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const len_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const metadata_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } }),
    } } });
    const values_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } }),
    } } });
    const fields = try std.testing.allocator.alloc(Gid, 3);
    fields[0] = len_gid;
    fields[1] = metadata_gid;
    fields[2] = values_gid;
    const result_gid = try refinements.appendEntity(.{ .@"struct" = .{ .type_id = 1, .fields = fields } });

    var results = [_]Inst{.{}};
    results[0].refinement = result_gid;
    const state = testState(&ctx, &results, &refinements);

    const intercepted = try UndefinedSafetyAnalysis.call(
        state,
        0,
        .{ .@"struct" = &.{ .type_id = 1, .fields = &.{} } },
        &.{},
        "hash_map.HashMap(u32,u32,hash_map.AutoContext(u32),80).valueIterator",
    );

    try std.testing.expect(intercepted);
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(len_gid).scalar.analyte.undefined_safety.?));
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(metadata_gid).pointer.analyte.undefined_safety.?));
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(values_gid).pointer.analyte.undefined_safety.?));
}

test "store with undefined type wrapper keeps state undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // First alloc at instruction 1, then store with .undefined wrapper
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    const scalar_type: tag.Type = .{ .scalar = .{} };
    const undef_type: tag.Type = .{ .undefined = .{ .to = &scalar_type } };
    try Inst.apply(state, 0, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = undef_type } } } });

    // Check the pointee's undefined state
    const pointee_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    const undef = refinements.at(pointee_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.undefined, std.meta.activeTag(undef));
}

test "store with defined value sets state to defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // First alloc at instruction 1, then store a defined value
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 0, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });

    // Check the pointee's undefined state
    const pointee_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    const undef = refinements.at(pointee_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(undef));
}

test "load from undefined value returns error" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc creates undefined pointee
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    // Load from undefined should error
    const result = Inst.apply(state, 1, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "load from defined value succeeds" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc and store a defined value
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } } } });

    // Load from defined should succeed
    try Inst.apply(state, 2, .{ .load = .{ .ptr = .{ .inst = 0 } } });
}

test "init_global leaves union container without undefined_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a union with two fields (all null/inactive initially)
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{ .fields = fields, .type_id = 5120 } });
    // Create pointer to the union (ptr_gid)
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = union_gid } } });

    // Initialize as undefined global
    const UndefinedSafety = @import("undefined_safety.zig").UndefinedSafety;
    const loc = tag.GlobalLocation{ .file = "test.zig", .line = 1, .column = 1 };
    UndefinedSafety.init_global(&refinements, ptr_gid, union_gid, &ctx, true, false, loc, null);

    // Union containers do not carry undefined_safety. Active/inactive state is
    // tracked by variant_safety and field payload state lives on field entities.
    try std.testing.expect(refinements.at(union_gid).@"union".analyte.undefined_safety == null);
    try std.testing.expect(refinements.at(union_gid).@"union".fields[0] == null);
    try std.testing.expect(refinements.at(union_gid).@"union".fields[1] == null);
}

test "valueCopy preserves union field undefined state without container undefined_safety" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a union with one active undefined field
    const field_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = .{ .function = "", .file = "test.zig", .line = 1, .column = 1 } } } },
    } });
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    fields[0] = field_gid;
    fields[1] = null;
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .fields = fields,
        .type_id = 5120,
    } });

    // Copy it
    const copy_gid = try refinements.valueCopy(union_gid);

    // Verify the copy has no union-level undefined_safety
    try std.testing.expect(refinements.at(copy_gid).@"union".analyte.undefined_safety == null);

    // Verify the active field's undefined_safety was preserved
    const copy_field_gid = refinements.at(copy_gid).@"union".fields[0].?;
    const us = refinements.at(copy_field_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expect(us == .undefined);
    try std.testing.expectEqualStrings("test.zig", us.undefined.meta.file);

    // Also verify inactive fields stay inactive
    try std.testing.expect(refinements.at(copy_gid).@"union".fields[1] == null);
}

test "set_union_tag does not set undefined_safety on union container" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{ .fields = fields, .type_id = 5120 } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = union_gid,
    } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .set_union_tag = .{ .ptr = .{ .inst = 0 }, .field_index = 1, .ty = .{ .scalar = .{} } } });

    const u = refinements.at(union_gid).@"union";
    try std.testing.expect(u.analyte.undefined_safety == null);
}

test "set_union_tag marks active field undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{ .fields = fields, .type_id = 5120 } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = union_gid,
    } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .set_union_tag = .{ .ptr = .{ .inst = 0 }, .field_index = 1, .ty = .{ .scalar = .{} } } });

    const field_gid = refinements.at(union_gid).@"union".fields[1].?;
    const us = refinements.at(field_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.undefined, std.meta.activeTag(us));
}

test "store with .null to optional sets inner to defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc at instruction 0 with optional type, then store null
    const scalar_type: tag.Type = .{ .scalar = .{} };
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .optional = .{ .to = &scalar_type } } } });

    // Store null to the optional - inner should be defined (null is a valid defined value)
    const null_type: tag.Type = .{ .null = .{ .to = &scalar_type } };
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 0, .ty = null_type } } } });

    // Check the pointee is an optional
    const pointee_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    try std.testing.expectEqual(.optional, std.meta.activeTag(refinements.at(pointee_gid).*));

    // Check the optional's inner value is a defined scalar
    const inner_gid = refinements.at(pointee_gid).optional.to;
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(inner_gid).*));
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(inner_gid).scalar.analyte.undefined_safety.?));
}

test "call errors on undefined arg to posix.close" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create undefined scalar (simulating undefined fd)
    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = undef_gid;

    const state = testState(&ctx, &results, &refinements);

    // posix.close with undefined fd arg should error
    const args = &[_]tag.Src{.{ .inst = 0 }};
    const result = Inst.call(state, 1, null, .{ .void = {} }, args, "std.posix.close");
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "call errors on a file with an undefined handle" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const handle_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const fields = try std.testing.allocator.dupe(Gid, &.{handle_gid});
    const file_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 1 } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = file_gid;
    const state = testState(&ctx, &results, &refinements);
    try std.testing.expectError(error.UseBeforeAssign, Inst.call(state, 1, null, .{ .void = {} }, &.{.{ .inst = 0 }}, "Io.File.close"));
}

fn undefinedBuffer(ctx: *Context, refinements: *Refinements) !Gid {
    const bytes_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
        .multiplicity = .region,
    } });
    return refinements.appendEntity(.{ .pointer = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
        .info = .{ .to = bytes_gid },
    } });
}

test "read defines a buffer that was undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const buffer_gid = try undefinedBuffer(&ctx, &refinements);

    var results: [3]Inst = @splat(.{});
    results[0].refinement = fd_gid;
    results[1].refinement = buffer_gid;
    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 2, null, .{ .errorunion = .{ .to = &.{ .scalar = .{} } } }, &.{ .{ .inst = 0 }, .{ .inst = 1 } }, "posix.read");

    const bytes_gid = refinements.at(buffer_gid).pointer.info.to;
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(bytes_gid).scalar.analyte.undefined_safety.?));
}

test "Io.File.readStreaming defines the buffers in its list" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const handle_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const fields = try std.testing.allocator.dupe(Gid, &.{handle_gid});
    const file_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 1 } });
    const io_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const buffer_gid = try undefinedBuffer(&ctx, &refinements);
    refinements.at(buffer_gid).pointer.info.multiplicity = .region;
    const list_gid = try refinements.appendEntity(.{ .pointer = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
        .info = .{ .to = buffer_gid },
    } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = file_gid;
    results[1].refinement = io_gid;
    results[2].refinement = list_gid;
    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 3, null, .{ .errorunion = .{ .to = &.{ .scalar = .{} } } }, &.{ .{ .inst = 0 }, .{ .inst = 1 }, .{ .inst = 2 } }, "Io.File.readStreaming");

    const bytes_gid = refinements.at(buffer_gid).pointer.info.to;
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(bytes_gid).scalar.analyte.undefined_safety.?));
}

test "call succeeds on defined arg to posix.close" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create defined scalar (valid fd)
    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    // posix.close with defined fd arg should succeed (no error)
    const args = &[_]tag.Src{.{ .inst = 0 }};
    try Inst.call(state, 1, null, .{ .void = {} }, args, "std.posix.close");
}

// =============================================================================
// BinOp tests - binary operations should error on undefined operands
// =============================================================================

const binop_tags = .{ .add, .sub, .mul, .bit_and, .bit_or, .xor, .cmp_eq, .cmp_neq, .cmp_gt, .cmp_gte, .cmp_lt, .cmp_lte, .add_with_overflow, .sub_with_overflow, .mul_with_overflow };

test "binop errors on undefined lhs" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = undef_gid;
    results[1].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    inline for (binop_tags) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } });
        const result = Inst.apply(state, 2, opcode);
        try std.testing.expectError(error.UseBeforeAssign, result);
    }
}

test "binop errors on undefined rhs" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = defined_gid;
    results[1].refinement = undef_gid;

    const state = testState(&ctx, &results, &refinements);

    inline for (binop_tags) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } });
        const result = Inst.apply(state, 2, opcode);
        try std.testing.expectError(error.UseBeforeAssign, result);
    }
}

// Non-overflow binops produce scalar result
const binop_tags_non_overflow = .{ .add, .sub, .mul, .bit_and, .bit_or, .xor, .cmp_eq, .cmp_neq, .cmp_gt, .cmp_gte, .cmp_lt, .cmp_lte };

test "binop succeeds on defined operands" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined1 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined2 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = defined1;
    results[1].refinement = defined2;

    const state = testState(&ctx, &results, &refinements);

    inline for (binop_tags_non_overflow) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } });
        try Inst.apply(state, 2, opcode);
    }
}

// =============================================================================
// Overflow operation tests - separate success tests since they create structs
// =============================================================================

const overflow_tags = .{ .add_with_overflow, .sub_with_overflow, .mul_with_overflow };

test "overflow ops succeed on defined operands" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined1 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined2 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = defined1;
    results[1].refinement = defined2;

    const state = testState(&ctx, &results, &refinements);

    inline for (overflow_tags) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } });
        try Inst.apply(state, 2, opcode);
        // Overflow ops create a struct with two fields
        const struct_gid = results[2].refinement.?;
        const s = refinements.at(struct_gid).@"struct";

        // Both fields should have undefined_safety set to defined
        const field0 = refinements.at(s.fields[0]).scalar;
        const field1 = refinements.at(s.fields[1]).scalar;
        try std.testing.expect(field0.analyte.undefined_safety != null);
        try std.testing.expect(field0.analyte.undefined_safety.? == .defined);
        try std.testing.expect(field1.analyte.undefined_safety != null);
        try std.testing.expect(field1.analyte.undefined_safety.? == .defined);
    }
}

// =============================================================================
// UnOp tests - unary operations should error on undefined operand
// =============================================================================

const unop_tags = .{ .ctz, .not, .trunc };

test "unop errors on undefined operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = undef_gid;

    const state = testState(&ctx, &results, &refinements);

    inline for (unop_tags) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .src = .{ .inst = 0 } });
        const result = Inst.apply(state, 1, opcode);
        try std.testing.expectError(error.UseBeforeAssign, result);
    }
}

test "unop succeeds on defined operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    inline for (unop_tags) |op| {
        const opcode = @unionInit(tag.AnyTag, @tagName(op), .{ .src = .{ .inst = 0 } });
        try Inst.apply(state, 1, opcode);
    }
}

test "error_set_has_value marks result defined for boolean use" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const interned_scalar: tag.Src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .error_set_has_value = .{ .src = interned_scalar } });
    try expectInstResultDefined(&refinements, &results, 0);

    try Inst.apply(state, 1, .{ .bool_or = .{
        .lhs = .{ .inst = 0 },
        .rhs = interned_scalar,
    } });
    try expectInstResultDefined(&refinements, &results, 1);
}

fn expectInstResultDefined(refinements: *Refinements, results: []Inst, index: usize) !void {
    const result_gid = results[index].refinement.?;
    const result_undef = refinements.at(result_gid).scalar.analyte.undefined_safety;
    try std.testing.expect(result_undef != null);
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_undef.?));
}

test "SIMD cmp_vector succeeds on defined operands and marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined1 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined2 = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = defined1;
    results[1].refinement = defined2;

    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 2, .{ .cmp_vector = .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } } });
    try expectInstResultDefined(&refinements, &results, 2);
}

test "SIMD cmp_vector errors on undefined operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = undef_gid;
    results[1].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 2, .{ .cmp_vector = .{ .lhs = .{ .inst = 0 }, .rhs = .{ .inst = 1 } } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "SIMD reduce succeeds on defined operand and marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .reduce = .{ .src = .{ .inst = 0 } } });
    try expectInstResultDefined(&refinements, &results, 1);
}

test "SIMD reduce errors on undefined operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = undef_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 1, .{ .reduce = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "SIMD splat succeeds on defined operand and marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = defined_gid;

    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .splat = .{ .src = .{ .inst = 0 } } });
    try expectInstResultDefined(&refinements, &results, 1);
}

test "SIMD splat errors on undefined operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = undef_gid;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 1, .{ .splat = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "select succeeds on defined operands and marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_mask = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined_a = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined_b = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = defined_mask;
    results[1].refinement = defined_a;
    results[2].refinement = defined_b;

    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 3, .{ .select = .{
        .mask = .{ .inst = 0 },
        .a = .{ .inst = 1 },
        .b = .{ .inst = 2 },
    } });

    try expectInstResultDefined(&refinements, &results, 3);
}

test "select errors on undefined mask" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const undef_mask = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const defined_a = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const defined_b = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = undef_mask;
    results[1].refinement = defined_a;
    results[2].refinement = defined_b;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 3, .{ .select = .{
        .mask = .{ .inst = 0 },
        .a = .{ .inst = 1 },
        .b = .{ .inst = 2 },
    } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "select errors on undefined selected operand" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const defined_mask = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const undef_a = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const defined_b = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    var results: [4]Inst = @splat(.{});
    results[0].refinement = defined_mask;
    results[1].refinement = undef_a;
    results[2].refinement = defined_b;

    const state = testState(&ctx, &results, &refinements);

    const result = Inst.apply(state, 3, .{ .select = .{
        .mask = .{ .inst = 0 },
        .a = .{ .inst = 1 },
        .b = .{ .inst = 2 },
    } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "aggregate_init incorporates undefined state from source elements" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create source scalars - one defined, one undefined
    const defined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const undefined_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = .{ .function = "test", .file = "test.zig", .line = 1, .column = 1 } } } },
    } });
    results[0].refinement = defined_gid;
    results[1].refinement = undefined_gid;

    // Create struct with two scalar fields using aggregate_init
    const struct_type = tag.Type{ .@"struct" = &.{
        .type_id = 100,
        .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
    } };
    const elements = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.apply(state, 2, .{ .aggregate_init = .{ .ty = struct_type, .elements = elements } });

    // Check the struct's fields
    const struct_gid = results[2].refinement.?;
    const struct_ref = refinements.at(struct_gid);
    const field0_gid = struct_ref.@"struct".fields[0];
    const field1_gid = struct_ref.@"struct".fields[1];

    // Field 0 should be defined (from defined source)
    const field0_undef = refinements.at(field0_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(field0_undef));

    // Field 1 should be undefined (from undefined source)
    const field1_undef = refinements.at(field1_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.undefined, std.meta.activeTag(field1_undef));
}

test "get_union_tag on union with no active variant marks result as undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a union with variant tracking but no active variant.
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const active_metas = try std.testing.allocator.alloc(?@import("../core.zig").Meta, 2);
    @memset(active_metas, null);
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .analyte = .{ .variant_safety = .{ .active_metas = active_metas } },
        .fields = fields,
        .type_id = 100,
    } });

    // Put union in results[0] as if it were loaded
    results[0].refinement = union_gid;

    // get_union_tag should succeed but mark result as undefined
    try Inst.apply(state, 1, .{ .get_union_tag = .{ .operand = 0 } });

    // Result should be a scalar marked as undefined
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(.undefined, std.meta.activeTag(result_ref.scalar.analyte.undefined_safety.?));
}

test "get_union_tag on union with no variant_safety marks result as undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a union with no variant_safety
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .fields = fields,
        .type_id = 100,
    } });

    // Put union in results[0]
    results[0].refinement = union_gid;

    // get_union_tag should succeed but mark result as undefined
    try Inst.apply(state, 1, .{ .get_union_tag = .{ .operand = 0 } });

    // Result should be a scalar marked as undefined
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(.undefined, std.meta.activeTag(result_ref.scalar.analyte.undefined_safety.?));
}

test "get_union_tag on union with empty active_metas marks result as undefined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a union with variant_safety where all active_metas are null
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    @memset(fields, null);
    const active_metas = try std.testing.allocator.alloc(?@import("../core.zig").Meta, 2);
    @memset(active_metas, null);

    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .analyte = .{ .variant_safety = .{ .active_metas = active_metas } },
        .fields = fields,
        .type_id = 100,
    } });

    // Put union in results[0]
    results[0].refinement = union_gid;

    // get_union_tag should succeed but mark result as undefined
    try Inst.apply(state, 1, .{ .get_union_tag = .{ .operand = 0 } });

    // Result should be a scalar marked as undefined
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(.undefined, std.meta.activeTag(result_ref.scalar.analyte.undefined_safety.?));
}

test "get_union_tag on union with active variant succeeds" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a field scalar for the active variant
    const field_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a union with an active variant
    const fields = try std.testing.allocator.alloc(?Gid, 2);
    fields[0] = field_gid; // First variant is active
    fields[1] = null;
    const active_metas = try std.testing.allocator.alloc(?@import("../core.zig").Meta, 2);
    active_metas[0] = .{ .function = "test", .file = "test.zig", .line = 1, .column = 1 };
    active_metas[1] = null;

    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .analyte = .{ .variant_safety = .{ .active_metas = active_metas } },
        .fields = fields,
        .type_id = 100,
    } });

    // Put union in results[0]
    results[0].refinement = union_gid;

    // get_union_tag should succeed because a variant is active
    try Inst.apply(state, 1, .{ .get_union_tag = .{ .operand = 0 } });

    // Result should be a defined scalar
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_ref.scalar.analyte.undefined_safety.?));
}

test "field value read from whole undefined union reports use before assign after tag check" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [5]Inst = @splat(.{});
    const state = fullTestState(&ctx, &results, &refinements);

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .@"union" = &.{
        .type_id = 100,
        .variants = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
    } } } });
    try Inst.apply(state, 1, .{ .store = .{
        .ptr = .{ .inst = 0 },
        .src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .undefined = .{ .to = &.{ .@"union" = &.{
            .type_id = 100,
            .variants = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
        } } } } } },
    } });
    try Inst.apply(state, 2, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    try Inst.apply(state, 3, .{ .get_union_tag = .{ .operand = 2 } });

    try Inst.apply(state, 3, .{ .cond_br = .{
        .branch = true,
        .condition_idx = 3,
        .union_tag = .{ .union_inst = 2, .field_index = 0, .field_type = .{ .scalar = .{} } },
    } });
    const result = Inst.apply(state, 4, .{ .struct_field_val = .{
        .operand = 2,
        .field_index = 0,
        .ty = .{ .scalar = .{} },
    } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

// =============================================================================
// Packed struct field tests - RMW pattern handling
// =============================================================================

test "load with is_packed_rmw skips undefined check and marks result defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Alloc creates pointer to undefined scalar (simulating packed struct backing byte)
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });

    // Verify pointee is undefined
    const ptr_gid = results[0].refinement.?;
    const pointee_gid = refinements.at(ptr_gid).pointer.info.to;
    try std.testing.expectEqual(.undefined, std.meta.activeTag(refinements.at(pointee_gid).scalar.analyte.undefined_safety.?));

    // Load with is_packed_rmw=true should NOT error even though pointee is undefined
    try Inst.apply(state, 1, .{ .load = .{ .ptr = .{ .inst = 0 }, .is_packed_rmw = true } });

    // Result should be marked as defined
    const result_gid = results[1].refinement.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(result_gid).scalar.analyte.undefined_safety.?));
}

test "load through packed_field pointer errors on undefined field" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a packed struct with undefined fields
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    fields[1] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 100,
    } });

    // Create a packed_field pointer to field 1 (which is undefined)
    const ptr_gid = try refinements.createPointerToPackedField(fields[1], .{}, .{
        .container_gid = struct_gid,
        .field_index = 1,
    });
    results[0].refinement = ptr_gid;

    // Load through packed_field pointer should error because field 1 is undefined
    const result = Inst.apply(state, 1, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    try std.testing.expectError(error.UseBeforeAssign, result);
}

test "load through packed_field pointer succeeds on defined field" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a packed struct with field 1 defined
    const fields = try std.testing.allocator.alloc(Gid, 2);
    fields[0] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    fields[1] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 100,
    } });

    // Create a packed_field pointer to field 1 (which is defined)
    const ptr_gid = try refinements.createPointerToPackedField(fields[1], .{}, .{
        .container_gid = struct_gid,
        .field_index = 1,
    });
    results[0].refinement = ptr_gid;

    // Load through packed_field pointer should succeed because field 1 is defined
    try Inst.apply(state, 1, .{ .load = .{ .ptr = .{ .inst = 0 } } });

    // Result should be marked as defined
    const result_gid = results[1].refinement.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(result_gid).scalar.analyte.undefined_safety.?));
}

test "store through packed_field pointer marks only that field as defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a packed struct with all undefined fields
    const fields = try std.testing.allocator.alloc(Gid, 3);
    fields[0] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    fields[1] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    fields[2] = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } },
    } });
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 100,
    } });

    // Create a packed_field pointer to field 1
    const ptr_gid = try refinements.createPointerToPackedField(fields[1], .{}, .{
        .container_gid = struct_gid,
        .field_index = 1,
    });
    results[0].refinement = ptr_gid;

    // Create a defined scalar as the source value
    const src_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    results[1].refinement = src_gid;

    // Store through packed_field pointer
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });

    // Field 0 should still be undefined
    try std.testing.expectEqual(.undefined, std.meta.activeTag(refinements.at(fields[0]).scalar.analyte.undefined_safety.?));

    // Field 1 should now be defined
    try std.testing.expectEqual(.defined, std.meta.activeTag(refinements.at(fields[1]).scalar.analyte.undefined_safety.?));

    // Field 2 should still be undefined
    try std.testing.expectEqual(.undefined, std.meta.activeTag(refinements.at(fields[2]).scalar.analyte.undefined_safety.?));
}

// =============================================================================
// Slice tag tests - slice should share region with source pointer
// =============================================================================

test "slice from pointer shares region and preserves defined state" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a defined region element
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a region pointing to the defined element
    const region_gid = makeRegion(&refinements, elem_gid);

    // Create a pointer to the region (like slice.ptr)
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = region_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Create a slice from the pointer - should share the same region
    try Inst.apply(state, 1, .{ .slice = .{
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        .ptr = .{ .inst = 0 },
    } });

    // Check slice was created
    const slice_gid = results[1].refinement.?;
    const slice_ref = refinements.at(slice_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(slice_ref.*));

    // Critical: the slice should point to the SAME region as the source pointer
    try std.testing.expectEqual(region_gid, slice_ref.pointer.info.to);

    // The region's element should still be defined
    const slice_elem_gid = slice_ref.pointer.info.to;
    const elem_undef = refinements.at(slice_elem_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(elem_undef));
}

test "slice from ptr_add result shares region and preserves defined state" {
    // This test simulates the sliceAsBytes pattern:
    // 1. slice_ptr extracts pointer from input slice
    // 2. pointer is stored into stack storage
    // 3. bitcast on the stack storage pointer
    // 4. pointer is loaded back through bitcast
    // 5. ptr_add is applied
    // 6. slice is created from ptr_add result
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a defined region element
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a region pointing to the defined element
    const region_gid = makeRegion(&refinements, elem_gid);

    // Create a slice (pointer to region) - this is the input slice
    const input_slice_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = region_gid,
    } } });

    var results: [8]Inst = @splat(.{});
    results[0].refinement = input_slice_gid;

    const state = testState(&ctx, &results, &refinements);

    // inst 1: slice_ptr - extract pointer from slice
    try Inst.apply(state, 1, .{ .slice_ptr = .{ .slice = 0 } });

    // inst 2: alloc - create stack storage for pointer (ptr-to-ptr-to-region)
    try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } });

    // inst 3: store - store the slice_ptr result into alloc
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .inst = 1 } } });

    // inst 4: bitcast - cast the alloc pointer type
    try Inst.apply(state, 4, .{ .bitcast = .{
        .src = .{ .inst = 2 },
        .ty = .{ .pointer = .{ .to = &.{
            .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } },
        } } },
    } });

    // inst 5: load - load the pointer through the bitcast
    try Inst.apply(state, 5, .{ .load = .{ .ptr = .{ .inst = 4 } } });

    // Check that load gets the pointer that was stored
    const loaded_gid = results[5].refinement.?;
    const loaded_ref = refinements.at(loaded_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(loaded_ref.*));
    // The loaded pointer should point to the same region
    try std.testing.expectEqual(region_gid, loaded_ref.pointer.info.to);

    // inst 6: ptr_add - pointer arithmetic (shares refinement)
    try Inst.apply(state, 6, .{ .ptr_add = .{ .ptr = .{ .inst = 5 } } });

    // inst 7: slice - create slice from ptr_add result
    try Inst.apply(state, 7, .{ .slice = .{
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        .ptr = .{ .inst = 6 },
    } });

    // Check slice was created and shares the region
    const slice_gid = results[7].refinement.?;
    const slice_ref = refinements.at(slice_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(slice_ref.*));
    try std.testing.expectEqual(region_gid, slice_ref.pointer.info.to);

    // The region's element should still be defined
    const slice_elem_gid = slice_ref.pointer.info.to;
    const elem_undef = refinements.at(slice_elem_gid).scalar.analyte.undefined_safety.?;
    try std.testing.expectEqual(.defined, std.meta.activeTag(elem_undef));
}

test "struct_field_val with region field succeeds" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    const allocator = std.testing.allocator;

    // Create a struct with a region field (e.g., struct { x: u32, arr: [4]u8 })
    // Field 0: scalar, Field 1: region
    const scalar_field_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const region_elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const region_field_gid = makeRegion(&refinements, region_elem_gid);

    const fields = try allocator.alloc(Gid, 2);
    // Note: fields is owned by the struct refinement and freed by refinements.deinit()
    fields[0] = scalar_field_gid;
    fields[1] = region_field_gid;

    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 0,
    } });

    var results: [2]Inst = @splat(.{ .refinement = struct_gid });
    const state = testState(&ctx, &results, &refinements);

    // struct_field_val on the region field should succeed (not panic)
    try Inst.apply(state, 1, .{ .struct_field_val = .{ .operand = 0, .field_index = 1, .ty = .{ .scalar = .{ .multiplicity = .region } } } });

    // Result should have a refinement
    try std.testing.expect(results[1].refinement != null);
}

// =============================================================================
// slice handler tests - verify slice pointer gets undefined_safety set
// =============================================================================

test "slice sets undefined_safety on result pointer" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a defined region element
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a region pointing to the defined element
    const region_gid = makeRegion(&refinements, elem_gid);

    // Create a pointer to the region - without undefined_safety set (simulating some edge case)
    const ptr_gid = try refinements.appendEntity(.{
        .pointer = .{
            .info = .{
                .to = region_gid,
                // No undefined_safety set
            },
        },
    });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Create a slice from the pointer
    try Inst.apply(state, 1, .{ .slice = .{
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        .ptr = .{ .inst = 0 },
    } });

    // The slice pointer itself should have undefined_safety = defined
    const slice_gid = results[1].refinement.?;
    const slice_ref = refinements.at(slice_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(slice_ref.*));
    try std.testing.expect(slice_ref.pointer.analyte.undefined_safety != null);
    try std.testing.expectEqual(.defined, std.meta.activeTag(slice_ref.pointer.analyte.undefined_safety.?));
}

// =============================================================================
// ptr_add handler tests - verify ptr_add result gets undefined_safety set
// =============================================================================

test "ptr_add sets undefined_safety on result pointer" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a defined region element
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a region pointing to the defined element
    const region_gid = makeRegion(&refinements, elem_gid);

    // Create a pointer to the region - with undefined_safety set
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = region_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // ptr_add creates a new pointer entity
    try Inst.apply(state, 1, .{ .ptr_add = .{ .ptr = .{ .inst = 0 } } });

    // The result pointer should have undefined_safety = defined
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.pointer.analyte.undefined_safety != null);
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_ref.pointer.analyte.undefined_safety.?));
}

test "ptr_sub sets undefined_safety on result pointer" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = region_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = ptr_gid;
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 1, .{ .ptr_sub = .{ .ptr = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.pointer.analyte.undefined_safety != null);
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_ref.pointer.analyte.undefined_safety.?));
}

// =============================================================================
// load handler tests - loading pointer with null undefined_safety
// =============================================================================

test "load pointer with null undefined_safety sets result to defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a scalar for the inner pointee
    const inner_scalar_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });

    // Create a pointer to the scalar - WITHOUT undefined_safety set (null)
    const inner_ptr_gid = try refinements.appendEntity(.{
        .pointer = .{
            .info = .{
                .to = inner_scalar_gid,
                // Note: analyte.undefined_safety is null by default
            },
        },
    });

    // Create a pointer-to-pointer (like stack storage for a pointer)
    const outer_ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{
        .to = inner_ptr_gid,
    } } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = outer_ptr_gid;

    const state = testState(&ctx, &results, &refinements);

    // Load through the outer pointer - this loads the inner pointer which has null undefined_safety
    try Inst.apply(state, 1, .{ .load = .{ .ptr = .{ .inst = 0 } } });

    // The result (loaded pointer) should have undefined_safety = defined
    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    // Before the fix, this would be null. After the fix, it should be defined.
    try std.testing.expect(result_ref.pointer.analyte.undefined_safety != null);
    try std.testing.expectEqual(.defined, std.meta.activeTag(result_ref.pointer.analyte.undefined_safety.?));
}

test "memset marks an undefined destination region as defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{ .multiplicity = .region } } } });
    const region_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    try std.testing.expect(refinements.at(region_gid).scalar.analyte.undefined_safety.? == .undefined);

    try Inst.apply(state, 1, .{ .memset = .{
        .dest = .{ .inst = 0 },
        .value = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } },
    } });
    try std.testing.expect(refinements.at(region_gid).scalar.analyte.undefined_safety.? == .defined);
}

test "memset through a pointer union marks every candidate as defined" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{ .multiplicity = .region } } } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{ .multiplicity = .region } } } });
    const first = refinements.at(results[0].refinement.?).pointer.info;
    const second = refinements.at(results[1].refinement.?).pointer.info;
    results[2].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
        .members = try std.testing.allocator.dupe(Refinements.Refinement.PointerInfo, &.{ first, second }),
    } });

    var memset_results = [_]Inst{ results[2], .{} };
    try Inst.apply(testState(&ctx, &memset_results, &refinements), 1, .{ .memset = .{
        .dest = .{ .inst = 0 },
        .value = .{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } },
    } });
    try std.testing.expect(refinements.at(first.to).scalar.analyte.undefined_safety.? == .defined);
    try std.testing.expect(refinements.at(second.to).scalar.analyte.undefined_safety.? == .defined);
}

test "memcpy from a pointer union propagates its least defined candidate" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const defined = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const undefined_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .undefined_safety = .{ .undefined = .{ .meta = ctx.meta } } } } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
        .members = try std.testing.allocator.dupe(Refinements.Refinement.PointerInfo, &.{ .{ .to = defined }, .{ .to = undefined_gid } }),
    } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{ .multiplicity = .region } } } });
    const dest_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    refinements.at(dest_gid).scalar.analyte.undefined_safety = .{ .defined = {} };

    // Copying undefined bytes is legal; reading them afterwards is not.
    try Inst.apply(state, 2, .{ .memcpy = .{ .dest = .{ .inst = 1 }, .src = .{ .inst = 0 } } });
    try std.testing.expect(refinements.at(dest_gid).scalar.analyte.undefined_safety.? == .undefined);
}

fn breakWithSlice(state: State) anyerror!void {
    try Inst.apply(state, 1, .{ .br = .{ .block = 0, .src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } } } });
}

test "a slice that both branches break with still points to its elements after the merge" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = fullTestState(&ctx, &results, &refinements);
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } });
    try Inst.cond_br(state, 2, breakWithSlice, breakWithSlice);

    const target_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    try std.testing.expect(refinements.at(target_gid).* == .scalar);
}

test "init_global gives the target of an undefined pointer a state" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const target_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target_gid } } });
    const global_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = slot_gid } } });
    @import("undefined_safety.zig").UndefinedSafety.init_global(&refinements, global_gid, slot_gid, &ctx, true, false, .{ .file = "test.zig", .line = 1, .column = 1 }, null);

    try std.testing.expectEqual(.undefined, std.meta.activeTag(refinements.at(target_gid).scalar.analyte.undefined_safety.?));
}

fn otherName(_: u32) []const u8 {
    return "element";
}

test "the name of a pointer doesn't replace that of the variable it points to" {
    const allocator = std.testing.allocator;
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    ctx.getName = &otherName;
    const results = try Inst.make_results_list(allocator, 3);
    defer Inst.clear_results_list(results, allocator);
    const state = testState(&ctx, results, &refinements);

    for ([_]?[]const u8{ "array", null }) |name| {
        const target = try refinements.appendEntity(.{ .scalar = .{} });
        refinements.at(target).scalar.analyte.undefined_safety = .{ .undefined = .{ .meta = ctx.meta, .name_when_set = name } };
        results[1].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
        refinements.at(results[1].refinement.?).pointer.analyte.undefined_safety = .{ .defined = {} };
        try Inst.apply(state, 2, .{ .dbg_var_val = .{ .ptr = 1, .name_id = 1 } });
        // Memory without a name of its own, e.g. on the heap, is called like the pointer
        try std.testing.expectEqualStrings(name orelse "element", refinements.at(target).scalar.analyte.undefined_safety.?.undefined.name_when_set.?);
    }
}

test "states are set once for values that refer to each other" {
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();
    const first = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = 1 } } });
    const second = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = first } } });
    refinements.at(second).pointer.analyte.undefined_safety = .{ .undefined = .{ .meta = .{ .function = "", .file = "", .line = 1 } } };

    @import("undefined_safety.zig").UndefinedSafety.setDefinedRecursive(&refinements, first);
    try std.testing.expect(refinements.at(first).pointer.analyte.undefined_safety.? == .defined);
    @import("undefined_safety.zig").UndefinedSafety.setNameOnUndefined(&refinements, first, "ring");
    try std.testing.expectEqualStrings("ring", refinements.at(second).pointer.analyte.undefined_safety.?.undefined.name_when_set.?);
}

test "a possible error is reported once for the same reason, and isn't an error" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buf);
    var ctx = Context.init(allocator, &writer);
    defer ctx.deinit();

    const Meta = @import("../core.zig").Meta;
    const UndefinedSafety = @import("undefined_safety.zig").UndefinedSafety;
    const made: Meta = .{ .function = "f", .file = "f.zig", .line = 1, .column = 2 };
    const branch: Meta = .{ .function = "f", .file = "f.zig", .line = 3, .column = 4 };
    const possible: UndefinedSafety = .{ .inconsistent = .{ .undefined_meta = made, .branch_meta = branch, .is_partly_filled = true } };
    try possible.reportInconsistentBranches(&ctx);
    const len = writer.end;
    try std.testing.expect(std.mem.startsWith(u8, writer.buffered(), "possible error: use of value that may be undefined"));
    try possible.reportInconsistentBranches(&ctx);
    try std.testing.expectEqual(len, writer.end);
    try std.testing.expectEqual(@as(u32, 1), ctx.possible_errors.count());

    // Another reason is another error
    const other: UndefinedSafety = .{ .inconsistent = .{ .undefined_meta = branch, .branch_meta = branch, .is_partly_filled = true } };
    try other.reportInconsistentBranches(&ctx);
    try std.testing.expectEqual(@as(u32, 2), ctx.possible_errors.count());

    const certain: UndefinedSafety = .{ .inconsistent = .{ .undefined_meta = made, .branch_meta = branch } };
    try std.testing.expectError(error.InconsistentBranches, certain.reportInconsistentBranches(&ctx));
    try std.testing.expectEqual(@as(u32, 2), ctx.possible_errors.count());
}

/// Merge two paths that leave a value in these states, which had the state `before` at first.
fn mergeStates(comptime merge_tag: anytype, multiplicity: @import("../core.zig").Multiplicity, before: anytype, paths: anytype) !bool {
    const UndefinedSafety = @import("undefined_safety.zig").UndefinedSafety;
    const allocator = std.testing.allocator;
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    _ = try refinements.appendEntity(.void); // what the function returns
    const gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = multiplicity } });
    refinements.at(gid).scalar.analyte.undefined_safety = before;

    var results: [1]Inst = @splat(.{});
    var tables: [2]Refinements = undefined;
    var branches: [2]?State = undefined;
    for (&tables, &branches, paths) |*table, *branch, path| {
        table.* = try refinements.clone(allocator);
        table.at(gid).scalar.analyte.undefined_safety = path;
        branch.* = fullTestState(&ctx, &results, table);
    }
    defer for (&tables) |*table| table.deinit();
    try UndefinedSafety.merge(&ctx, merge_tag, &refinements, gid, &branches, &.{ gid, gid });
    return refinements.at(gid).scalar.analyte.undefined_safety.?.inconsistent.is_partly_filled;
}

test "an array is partly filled if only a loop left it undefined" {
    const UndefinedSafety = @import("undefined_safety.zig").UndefinedSafety;
    const meta: @import("../core.zig").Meta = .{ .function = "f", .file = "f.zig", .line = 1 };
    const set: UndefinedSafety = .{ .defined = {} };
    const unset: UndefinedSafety = .{ .undefined = .{ .meta = meta } };
    const unclear: UndefinedSafety = .{ .inconsistent = .{ .undefined_meta = meta, .branch_meta = meta } };
    const partly: UndefinedSafety = .{ .inconsistent = .{ .undefined_meta = meta, .branch_meta = meta, .is_partly_filled = true } };

    try std.testing.expect(try mergeStates(.loop, .region, unset, [_]UndefinedSafety{ set, unset }));
    // The loop made it undefined again
    try std.testing.expect(!try mergeStates(.loop, .region, set, [_]UndefinedSafety{ set, unset }));
    // Only an array can be partly filled
    try std.testing.expect(!try mergeStates(.loop, .single, unset, [_]UndefinedSafety{ set, unset }));
    // A branch outside of a loop is a reason of its own, unless it only keeps what a loop did
    try std.testing.expect(!try mergeStates(.cond_br, .region, unset, [_]UndefinedSafety{ set, unset }));
    try std.testing.expect(!try mergeStates(.cond_br, .region, partly, [_]UndefinedSafety{ partly, unset }));
    try std.testing.expect(!try mergeStates(.cond_br, .region, partly, [_]UndefinedSafety{ partly, unclear }));
    try std.testing.expect(try mergeStates(.cond_br, .region, partly, [_]UndefinedSafety{ partly, set }));
    try std.testing.expect(try mergeStates(.cond_br, .single, partly, [_]UndefinedSafety{ partly, partly }));
    // The result of a function can tell which path it took
    try std.testing.expect(!try mergeStates(.early_return, .region, unset, [_]UndefinedSafety{ partly, set }));
    try std.testing.expect(try mergeStates(.early_return, .region, unset, [_]UndefinedSafety{ partly, partly }));
}

test "memcpy from a constant sets the destination" {
    var ctx, var refinements = initTest();
    defer ctx.deinit();
    defer refinements.deinit();
    _ = try refinements.appendEntity(.void);
    const array_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
    refinements.at(array_gid).scalar.analyte.undefined_safety = .{ .undefined = .{ .meta = ctx.meta } };
    const pointer_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid } } });
    refinements.at(pointer_gid).pointer.analyte.undefined_safety = .{ .defined = {} };

    var results: [2]Inst = @splat(.{});
    results[0].refinement = pointer_gid;
    const state = fullTestState(&ctx, &results, &refinements);
    try Inst.apply(state, 1, .{ .memcpy = .{
        .dest = .{ .inst = 0 },
        .src = .{ .interned = .{ .ip_idx = 7, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } },
    } });
    try std.testing.expect(refinements.at(array_gid).scalar.analyte.undefined_safety.? == .defined);
}
