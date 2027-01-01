const std = @import("std");
const exported = @import("exported.zig");
const Context = @import("Context.zig");
const Refinements = @import("Refinements.zig");
const Type = @import("core.zig").Type;
const Inst = @import("Inst.zig");
const State = @import("lib.zig").State;
const tag = @import("tag.zig");

const int: Type = .{ .scalar = .{} };
/// struct { value: int, next: ?*@This() }
const node: Type = .{ .@"struct" = &.{ .type_id = 7, .fields = &.{ int, .{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .recursive = 7 } } } } } } } };

fn getType(type_id: u32) ?*const Type {
    return if (type_id == 7) &node else null;
}

fn initContext(writer: *std.Io.Writer) Context {
    var ctx = Context.init(std.testing.allocator, writer);
    ctx.getType = &getType;
    ctx.exported = .{ .function = "lib.f", .file = "lib.zig", .line = 3 };
    return ctx;
}

test "what an argument points to belongs to the caller" {
    var buffer: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = initContext(&discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();

    const gid = exported.createValue(&refinements, &ctx, &.{ .pointer = .{ .to = &int } });
    const target = refinements.at(refinements.at(gid).pointer.info.to).scalar;
    try std.testing.expect(target.analyte.memory_safety.?.allocated.from_caller);
    try std.testing.expect(target.analyte.undefined_safety.? == .defined);
    refinements.testValid(0);
}

test "a list from the caller has three nodes" {
    var buffer: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = initContext(&discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();

    var gid = refinements.at(exported.createValue(&refinements, &ctx, &.{ .pointer = .{ .to = &node } })).pointer.info.to;
    for ([_]bool{ false, false, true }) |is_last| {
        const next = refinements.at(refinements.at(gid).@"struct".fields[1]).optional;
        try std.testing.expectEqual(is_last, next.analyte.null_safety.? == .null);
        gid = refinements.at(next.to).pointer.info.to;
    }
    try std.testing.expect(refinements.at(gid).* == .recursive);
    refinements.testValid(0);
}

test "a global that starts without a value can have any" {
    var buffer: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = initContext(&discarding.writer);
    defer ctx.deinit();
    const pointer: Type = .{ .pointer = .{ .to = &int } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .undefined = .{ .to = &int } }, .loc = .{} },
        .{ .ip_idx = 2, .ty = .{ .null = .{ .to = &pointer } }, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(std.testing.allocator, &ctx, &global_defs);
    defer refinements.deinit();
    exported.forgetGlobal(&refinements, &ctx, 1, &int);
    exported.forgetGlobal(&refinements, &ctx, 2, &.{ .optional = .{ .to = &pointer } });

    const number = refinements.at(refinements.at(refinements.getGlobal(1).?).pointer.info.to).scalar;
    try std.testing.expect(number.analyte.undefined_safety.? == .defined);
    const optional = refinements.at(refinements.at(refinements.getGlobal(2).?).pointer.info.to).optional;
    try std.testing.expect(optional.analyte.null_safety.? == .unknown);
    const target = refinements.at(refinements.at(optional.to).pointer.info.to).scalar;
    try std.testing.expect(target.analyte.memory_safety.?.allocated.from_caller);
    refinements.testValid(0);
}

test "a global is taken to be set where it is unwrapped, but not what C code passes" {
    var buffer: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buffer);
    var ctx = initContext(&discarding.writer);
    defer ctx.deinit();
    const pointer: Type = .{ .pointer = .{ .to = &int } };
    const optional: Type = .{ .optional = .{ .to = &pointer } };
    const global_defs = [_]Refinements.GlobalDef{.{ .ip_idx = 1, .ty = .{ .null = .{ .to = &pointer } }, .loc = .{} }};
    var refinements = Refinements.initWithGlobals(std.testing.allocator, &ctx, &global_defs);
    defer refinements.deinit();
    exported.forgetGlobal(&refinements, &ctx, 1, &optional);
    const arg = exported.createValue(&refinements, &ctx, &.{ .pointer = .{ .to = &optional } });

    for ([_]tag.Src{ .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &optional } } } }, .{ .inst = 0 } }) |ptr| {
        var results: [5]Inst = @splat(.{});
        results[0].refinement = arg;
        const state: State = .{ .ctx = &ctx, .results = &results, .refinements = &refinements, .return_gid = 0 };
        try Inst.apply(state, 1, .{ .load = .{ .ptr = ptr } });
        try Inst.apply(state, 2, .{ .is_non_null = .{ .src = .{ .inst = 1 } } });
        try Inst.apply(state, 3, .{ .cond_br = .{ .branch = true, .condition_idx = 2 } }); // the safety check of `.?`
        const result = Inst.apply(state, 4, .{ .optional_payload = .{ .src = .{ .inst = 1 } } });
        if (ptr == .interned) try result else try std.testing.expectError(error.UncheckedOptionalUnwrap, result);
    }
}
