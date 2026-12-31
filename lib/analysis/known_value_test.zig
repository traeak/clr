const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const core = @import("../core.zig");
const tag = @import("../tag.zig");
const Gid = Refinements.Gid;

const expectEqual = std.testing.expectEqual;
const allocator = std.testing.allocator;

const scalar: tag.Type = .{ .scalar = .{} };
/// struct { a: u8, b: ?u8, c: [n]u8 }
const struct_type: core.StructType = .{ .type_id = 1, .fields = &.{
    scalar,
    .{ .optional = .{ .to = &scalar } },
    .{ .scalar = .{ .multiplicity = .region } },
} };

fn constant(value: ?i64) tag.Src {
    return .{ .interned = .{ .ip_idx = 0, .ty = scalar, .value = value } };
}

/// Result 0 is a pointer to a new struct, and 1 to its first field.
const Test = struct {
    buffer: [4096]u8 = undefined,
    discarding: std.Io.Writer.Discarding = undefined,
    ctx: Context = undefined,
    refinements: Refinements = undefined,
    results: [12]Inst = @splat(.{}),

    fn init(self: *Test) !State {
        self.discarding = .init(&self.buffer);
        self.ctx = .init(allocator, &self.discarding.writer);
        self.ctx.meta.function = "test_func";
        self.refinements = .init(allocator);
        const state: State = .{ .ctx = &self.ctx, .results = &self.results, .refinements = &self.refinements, .return_gid = 0 };
        try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .@"struct" = &struct_type } } });
        try fieldPtr(state, 1, 0, scalar);
        return state;
    }

    fn deinit(self: *Test) void {
        self.refinements.deinit();
        self.ctx.deinit();
    }
};

fn fieldPtr(state: State, index: usize, field_index: usize, ty: tag.Type) !void {
    try Inst.apply(state, index, .{ .struct_field_ptr = .{ .base = .{ .inst = 0 }, .field_index = field_index, .ty = .{ .pointer = .{ .to = &ty } } } });
}

fn store(state: State, ptr: usize, src: tag.Src) !void {
    try Inst.apply(state, 11, .{ .store = .{ .ptr = .{ .inst = ptr }, .src = src } });
}

/// What a load finds. Uses result 10.
fn loaded(state: State, ptr: usize) !?i64 {
    try Inst.apply(state, 10, .{ .load = .{ .ptr = .{ .inst = ptr } } });
    return tag.splatKnownValue(state.refinements, state.results[10].refinement.?);
}

test "the value of a field is known after a store" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try store(state, 1, constant(3));
    try expectEqual(3, try loaded(state, 1));
    try store(state, 1, constant(null));
    try expectEqual(null, try loaded(state, 1));
}

test "variables, optionals and arrays aren't tracked" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try Inst.apply(state, 2, .{ .alloc = .{ .ty = scalar } });
    try store(state, 2, constant(3));
    try expectEqual(null, try loaded(state, 2));

    // Also not if a known value is copied
    try store(state, 1, constant(3));
    _ = try loaded(state, 1);
    try Inst.apply(state, 3, .{ .wrap_optional = .{ .src = .{ .inst = 10 }, .ty = .{ .optional = .{ .to = &scalar } } } });
    try fieldPtr(state, 4, 1, struct_type.fields[1]);
    try store(state, 4, .{ .inst = 3 });
    const target = state.refinements.at(state.refinements.at(state.results[4].refinement.?).pointer.info.to).*;
    try expectEqual(null, state.refinements.at(target.optional.to).scalar.analyte.known_value);
    try store(state, 2, .{ .inst = 10 });
    try expectEqual(null, try loaded(state, 2));
}

test "copying a struct copies its values" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try store(state, 1, constant(3));
    try Inst.apply(state, 2, .{ .load = .{ .ptr = .{ .inst = 0 } } });
    try store(state, 1, constant(4));
    try expectEqual(4, try loaded(state, 1));
    try store(state, 0, .{ .inst = 2 });
    try expectEqual(3, try loaded(state, 1));
}

test "assembly and atomic operations make values unknown" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    for ([_]tag.AnyTag{ .{ .assembly = .{} }, .{ .atomic_rmw = .{} }, .{ .cmpxchg_weak = .{} }, .{ .atomic_store_seq_cst = .{} } }) |any_tag| {
        try store(state, 1, constant(3));
        try expectEqual(3, try loaded(state, 1));
        try Inst.apply(state, 5, any_tag);
        try expectEqual(null, try loaded(state, 1));
    }
    // It is still tracked
    try store(state, 1, constant(4));
    try expectEqual(4, try loaded(state, 1));
}

test "a field isn't tracked anymore after a cast of its address" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try Inst.apply(state, 2, .{ .bitcast = .{ .src = .{ .inst = 1 }, .ty = scalar } }); // @intFromPtr
    try store(state, 1, constant(3));
    try expectEqual(null, try loaded(state, 1));
}

test "a field isn't tracked anymore after its address is stored in a global" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &scalar } } } });
    try state.refinements.global_map.put(77, state.results[2].refinement.?);
    try Inst.apply(state, 11, .{ .store = .{ .ptr = .{ .interned = .{ .ip_idx = 77, .ty = scalar } }, .src = .{ .inst = 1 } } });
    try store(state, 1, constant(3));
    try expectEqual(null, try loaded(state, 1));
}

test "results of known operands" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    const cases = [_]struct { tag.AnyTag, ?i64 }{
        .{ .{ .add = .{ .lhs = constant(2), .rhs = constant(3), .is_exact = true } }, 5 },
        .{ .{ .add = .{ .lhs = constant(2), .rhs = constant(3) } }, null }, // can wrap
        .{ .{ .sub = .{ .lhs = constant(2), .rhs = constant(3), .is_exact = true } }, -1 },
        .{ .{ .add = .{ .lhs = constant(std.math.maxInt(i64)), .rhs = constant(1), .is_exact = true } }, null },
        .{ .{ .add = .{ .lhs = constant(2), .rhs = constant(null), .is_exact = true } }, null },
        .{ .{ .cmp_lt = .{ .lhs = constant(2), .rhs = constant(3) } }, 1 },
        .{ .{ .cmp_gte = .{ .lhs = constant(2), .rhs = constant(3) } }, 0 },
        .{ .{ .cmp_eq = .{ .lhs = constant(3), .rhs = constant(3) } }, 1 },
        .{ .{ .not = .{ .src = constant(0), .is_bool = true } }, 1 },
        .{ .{ .not = .{ .src = constant(0) } }, null },
        .{ .{ .intcast = .{ .src = constant(7) } }, 7 },
        .{ .{ .trunc = .{ .src = constant(256) } }, null },
        .{ .{ .popcount = .{ .src = constant(7) } }, null },
        .{ .{ .float_from_int = .{ .src = constant(7) } }, null },
    };
    for (cases) |case| {
        const any_tag, const expected = case;
        try Inst.apply(state, 2, any_tag);
        try expectEqual(expected, tag.splatKnownValue(state.refinements, state.results[2].refinement.?));
    }
}

test "an overflow makes the result unknown" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    for ([_]struct { i64, ?i64 }{ .{ 2, 3 }, .{ 3, null } }) |case| {
        const operand, const expected = case;
        try Inst.apply(state, 2, .{ .add_with_overflow = .{ .lhs = constant(operand), .rhs = constant(1), .int = .{ .is_signed = false, .bits = 2 } } });
        const fields = state.refinements.at(state.results[2].refinement.?).@"struct".fields;
        try expectEqual(expected, tag.splatKnownValue(state.refinements, fields[0]));
        try expectEqual(null, tag.splatKnownValue(state.refinements, fields[1]));
    }
}

test "a cast integer keeps its value if it fits" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    for ([_]struct { i64, ?core.IntType, ?i64 }{
        .{ 3, .{ .is_signed = false, .bits = 8 }, 3 },
        .{ -1, .{ .is_signed = false, .bits = 8 }, null },
        .{ 200, .{ .is_signed = true, .bits = 8 }, null },
        .{ 1, null, null }, // e.g. an enum
    }) |case| {
        const value, const int, const expected = case;
        try store(state, 1, constant(value));
        _ = try loaded(state, 1);
        try Inst.apply(state, 2, .{ .bitcast = .{ .src = .{ .inst = 10 }, .ty = scalar, .int = int } });
        try expectEqual(expected, tag.splatKnownValue(state.refinements, state.results[2].refinement.?));
    }
}

test "integer types" {
    const IntType = core.IntType;
    try std.testing.expect((IntType{ .is_signed = true, .bits = 8 }).fits(-128));
    try std.testing.expect(!(IntType{ .is_signed = true, .bits = 8 }).fits(128));
    try std.testing.expect(!(IntType{ .is_signed = false, .bits = 8 }).fits(-1));
    try std.testing.expect((IntType{ .is_signed = false, .bits = 64 }).fits(std.math.maxInt(i64)));
    try std.testing.expect((IntType{ .is_signed = false, .bits = 0 }).fits(0));
}

fn setsThree(state: State) anyerror!void {
    try Inst.apply(state, 11, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = constant(3) } });
}
fn setsFour(state: State) anyerror!void {
    try Inst.apply(state, 11, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = constant(4) } });
}
fn mustNotRun(_: State) anyerror!void {
    return error.TestUnexpectedResult;
}

test "a value is known after branches if they agree" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try Inst.cond_br(state, 5, setsThree, setsThree);
    try expectEqual(3, try loaded(state, 1));
    try Inst.cond_br(state, 5, setsThree, setsFour);
    try expectEqual(null, try loaded(state, 1));
}

fn storesConstant(comptime value: i64) core.FnInterpreter {
    return struct {
        fn run(ctx: *Context, refinements: *Refinements, return_gid: Gid, args: []const Gid) anyerror!Gid {
            var results: [12]Inst = @splat(.{});
            results[1].refinement = args[0];
            const state: State = .{
                .ctx = ctx,
                .results = &results,
                .refinements = refinements,
                .return_gid = return_gid,
            };
            try store(state, 1, constant(value));
            return return_gid;
        }
    }.run;
}

test "a value is only known after a call through a pointer to one function" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    for ([_]struct { []const core.FnInterpreter, ?i64 }{
        .{ &.{storesConstant(3)}, 3 },
        .{ &.{ storesConstant(3), storesConstant(4) }, null },
        .{ &.{ storesConstant(4), storesConstant(3) }, null },
        .{ &.{}, null },
    }) |case| {
        const choices, const expected = case;
        try store(state, 1, constant(5));
        const gid = try state.refinements.appendEntity(.{ .fnptr = .{ .choices = try allocator.dupe(core.FnInterpreter, choices) } });
        tag.splatInit(state.refinements, gid, state.ctx, .runtime);
        state.results[2].refinement = gid;
        try Inst.call(state, 3, Inst.IndirectCall{ .inst = 2 }, .void, &.{.{ .inst = 1 }}, "function");
        try expectEqual(expected, try loaded(state, 1));
    }
}

test "only the branch or case that is known runs" {
    var t: Test = .{};
    const state = try t.init();
    defer t.deinit();
    try expectEqual(Inst.PathEnd.jumped, try Inst.known_cond_br(state, 5, setsThree, mustNotRun, true, .{ .goes_on, .goes_on }));
    try expectEqual(3, try loaded(state, 1));
    try expectEqual(true, Inst.known_condition(state, 10));
    try expectEqual(1, Inst.known_case(state, 10, &.{ &.{.{ 0, 2 }}, &.{ .{ 9, 9 }, .{ 3, 5 } }, &.{} }));
    try expectEqual(1, Inst.known_case(state, 10, &.{ &.{.{ 0, 2 }}, &.{} }));
    try expectEqual(null, Inst.known_case(state, 10, &.{ &.{.{ 0, 2 }}, &.{.{ 4, 4 }} }));
    _ = try Inst.known_switch_br(state, 6, .{ mustNotRun, setsFour }, 1, .{ .goes_on, .goes_on });
    try expectEqual(4, try loaded(state, 1));
}
