const std = @import("std");
const compiler = @import("compiler");
const counted_loops = @import("counted_loops.zig");
const Air = compiler.Air;
const Ref = Air.Inst.Ref;
const Tag = Air.Inst.Tag;
const Data = Air.Inst.Data;

const no_type: @FieldType(@FieldType(Data, "ty_op"), "ty") = .{ .ip_index = .none };

fn inst(i: u32) Ref {
    return @as(Air.Inst.Index, @enumFromInt(i)).toRef();
}

/// Stands for the array length 3
const three: Ref = .fromIntern(.u8_type);

const Constants = struct {
    pub fn get(_: @This(), ref: Ref) ?u64 {
        if (ref == three) return 3;
        return switch (ref.toInterned() orelse return null) {
            .zero_usize => 0,
            .one_usize => 1,
            else => null,
        };
    }
};

const zero: Ref = .fromIntern(.zero_usize);
const one: Ref = .fromIntern(.one_usize);

/// for (array) |item| { use(item); }
const ForLoop = struct {
    tags: [15]Tag = .{
        .alloc, // 0: counter
        .store, // 1: counter = 0
        .block, // 2: around the loop
        .loop, // 3
        .load, // 4: counter
        .block, // 5: around the body
        .cmp_lt, // 6: counter < 3
        .array_elem_val, // 7: uses 4
        .br, // 8: end of the body
        .br, // 9: exit
        .cond_br, // 10
        .add, // 11: counter + 1
        .store, // 12: counter = 11
        .repeat, // 13
        .load, // 14: counter, after the loop
    },
    data: [15]Data = .{
        .{ .ty = no_type },
        .{ .bin_op = .{ .lhs = inst(0), .rhs = zero } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 6 } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 8 } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 14 } },
        .{ .bin_op = .{ .lhs = inst(4), .rhs = three } },
        .{ .bin_op = .{ .lhs = .none, .rhs = inst(4) } },
        .{ .br = .{ .block_inst = @enumFromInt(5), .operand = .none } },
        .{ .br = .{ .block_inst = @enumFromInt(2), .operand = .none } },
        .{ .pl_op = .{ .operand = inst(6), .payload = 17 } },
        .{ .bin_op = .{ .lhs = inst(4), .rhs = one } },
        .{ .bin_op = .{ .lhs = inst(0), .rhs = inst(11) } },
        .{ .repeat = .{ .loop_inst = @enumFromInt(3) } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
    },
    extra: [23]u32 = .{
        1, 4, 0, 1, 2, 14, // main body
        1, 3, // 2
        5, 4, 5, 11, 12, 13, // 3
        2, 6, 10, // 5
        2, 1, 0, 7, 8, 9, // 10
    },

    fn find(self: *const ForLoop, arena: std.mem.Allocator) counted_loops.Result {
        return counted_loops.find(arena, Constants{}, &self.tags, &self.data, &self.extra);
    }

    fn expectUncounted(self: *const ForLoop) !void {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const result = self.find(arena.allocator());
        try std.testing.expectEqual(0, result.loops.items.len);
        try std.testing.expectEqual(null, result.counters.get(4));
    }
};

test "a for loop over an array is counted" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const program: ForLoop = .{};
    const result = program.find(arena.allocator());
    try std.testing.expectEqual(1, result.loops.items.len);
    try std.testing.expectEqual(counted_loops.CountedLoop{ .loop = 3, .block = 5, .cond_br = 10, .runs = .{ .constant = 3 } }, result.loops.items[0]);
    try std.testing.expectEqual(counted_loops.Counter{ .run_of = 3 }, result.counters.get(4).?);
    // After the loop, the counter isn't the number of a run
    try std.testing.expectEqual(null, result.counters.get(14));
}

test "a loop in a case of a switch is counted" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const program: ForLoop = .{};
    const tags = program.tags ++ [_]Tag{ .switch_br, .unreach };
    const data = program.data ++ [_]Data{
        .{ .pl_op = .{ .operand = .none, .payload = 28 } }, // 15
        .{ .no_op = {} }, // 16
    };
    const other_case = [_]u32{ 1, 0, 1, @intFromEnum(one), 16 };
    var extra = program.extra ++ [_]u32{
        4, 0, 1, 15, 14, // main body
        10, 1, 0, 0, // 15: ten cases, so two words of branch hints
    } ++ @as([9 * other_case.len]u32, undefined) ++ [_]u32{
        1, 1, 1, @intFromEnum(one), @intFromEnum(zero), @intFromEnum(three), 2, // a value and a range
        16, // else
    };
    extra[0] = 23;
    for (0..9) |i| @memcpy(extra[32 + i * other_case.len ..][0..other_case.len], &other_case);
    const result = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(1, result.loops.items.len);
    try std.testing.expectEqual(3, result.loops.items[0].loop);
    try std.testing.expectEqual(counted_loops.Counter{ .run_of = 3 }, result.counters.get(4).?);
    try std.testing.expectEqual(null, result.counters.get(14));
}

test "a loop is counted by the length of a slice that is taken before it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var program: ForLoop = .{};
    program.data[6].bin_op.rhs = inst(14);
    program.tags[14] = .slice_len;
    program.data[14].ty_op.operand = inst(20);
    const result = program.find(arena.allocator());
    try std.testing.expectEqual(1, result.loops.items.len);
    try std.testing.expectEqual(counted_loops.Runs{ .slice = 20 }, result.loops.items[0].runs);

    program = .{};
    program.data[6].bin_op.rhs = inst(7);
    program.tags[7] = .slice_len; // in the loop, so it can change
    program.data[7] = .{ .ty_op = .{ .ty = no_type, .operand = inst(20) } };
    try program.expectUncounted();
}

/// if (a.len == b.len) {} else unreachable; for (a) |item| { use(item); }
fn checkedLengths(program: *const ForLoop, arena: std.mem.Allocator, order: [6]u32) []const u32 {
    const lengths = [_]Tag{ .slice_len, .slice_len, .cmp_eq, .block, .cond_br, .br, .unreach };
    const tags = program.tags ++ lengths;
    var data = program.data ++ [_]Data{
        .{ .ty_op = .{ .ty = no_type, .operand = inst(30) } }, // 15
        .{ .ty_op = .{ .ty = no_type, .operand = inst(31) } }, // 16
        .{ .bin_op = .{ .lhs = inst(15), .rhs = inst(16) } }, // 17
        .{ .ty_pl = .{ .ty = no_type, .payload = 30 } }, // 18
        .{ .pl_op = .{ .operand = inst(17), .payload = 32 } }, // 19
        .{ .br = .{ .block_inst = @enumFromInt(18), .operand = .none } }, // 20
        .{ .no_op = {} }, // 21
    };
    data[6].bin_op.rhs = inst(15);
    var extra = program.extra ++ [_]u32{
        6, 0, 0, 0, 0, 0, 0, // main body
        1, 19, // 18
        1, 1, 0, 20, 21, // 19
    };
    extra[0] = 23;
    @memcpy(extra[24..30], &order);
    const result = counted_loops.find(arena, Constants{}, &tags, &data, &extra);
    return result.loops.items[0].same_length;
}

test "slices whose lengths are checked before the loop are as long as each other" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const program: ForLoop = .{};
    try std.testing.expectEqualSlices(u32, &.{ 30, 31 }, checkedLengths(&program, arena.allocator(), .{ 0, 1, 15, 16, 18, 2 }));
    // The check comes after the loop
    try std.testing.expectEqualSlices(u32, &.{30}, checkedLengths(&program, arena.allocator(), .{ 0, 1, 15, 16, 2, 18 }));
}

test "a loop isn't counted if the counter doesn't take every value once" {
    var program: ForLoop = .{};
    program.data[1].bin_op.rhs = one; // starts at 1
    try program.expectUncounted();

    program = .{};
    program.data[11].bin_op.rhs = three; // step of 3
    try program.expectUncounted();

    program = .{};
    program.data[6].bin_op.rhs = inst(7); // the limit isn't constant
    try program.expectUncounted();

    program = .{};
    program.data[9].br.block_inst = @enumFromInt(5); // goes on after the last run
    try program.expectUncounted();

    program = .{};
    program.data[8] = .{ .repeat = .{ .loop_inst = @enumFromInt(3) } }; // skips the step
    program.tags[8] = .repeat;
    try program.expectUncounted();
}

test "a loop isn't counted if the counter is changed somewhere else" {
    var program: ForLoop = .{};
    program.tags[14] = .bit_cast; // the address is used for something
    try program.expectUncounted();

    program = .{};
    program.tags[7] = .store; // a third store
    program.data[7] = .{ .bin_op = .{ .lhs = inst(0), .rhs = one } };
    try program.expectUncounted();

    program = .{};
    program.extra[2] = @intFromEnum(inst(0)); // used by an instruction with a longer payload
    program.extra[1] = 0;
    try program.expectUncounted();
}

/// Sets the words that an instruction doesn't use, which hold whatever was in memory before
fn setUnusedWords(datum: *Data, first: usize, value: Ref) void {
    const words: *[@sizeOf(Data) / 4]u32 = @ptrCast(@alignCast(datum));
    @memset(words[first..2], @intFromEnum(value));
}

test "memory that was never set doesn't count as a use of the counter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    // The name "slot" fills one word. In the next one, only the zero at the end is set.
    const program: ForLoop = .{};
    const tags = program.tags ++ [_]Tag{ .dbg_var_val, .unreach, .is_non_null, .alloc };
    var data = program.data ++ [_]Data{
        .{ .pl_op = .{ .operand = inst(7), .payload = 23 } },
        .{ .no_op = {} },
        .{ .un_op = inst(7) },
        .{ .ty = no_type },
    };
    const extra = program.extra ++ [_]u32{ std.mem.bytesToValue(u32, "slot"), std.mem.bytesToValue(u32, "\x00\x00\x00\x80") };
    try std.testing.expectEqual(@intFromEnum(inst(0)), extra[24]);
    const named = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(1, named.loops.items.len);

    setUnusedWords(&data[16], 0, inst(0));
    setUnusedWords(&data[17], 1, inst(0));
    setUnusedWords(&data[18], 1, inst(0));
    setUnusedWords(&data[13], 1, inst(0)); // repeat
    const unset = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(1, unset.loops.items.len);

    // What comes after the name is a use again
    const used = extra ++ [_]u32{@intFromEnum(inst(0))};
    const result = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &used);
    try std.testing.expectEqual(0, result.loops.items.len);

    // So is the operand of an instruction that uses one word
    data[17] = .{ .un_op = inst(0) };
    const operand = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(0, operand.loops.items.len);
}

test "a loop isn't counted if the counter is only reset outside of an outer loop" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const program: ForLoop = .{};
    const tags = program.tags ++ [_]Tag{.loop}; // 15
    const data = program.data ++ [_]Data{.{ .ty_pl = .{ .ty = no_type, .payload = 23 } }};
    var extra = program.extra ++ [_]u32{ 1, 2 };
    extra[4] = 15; // the outer loop takes the place of block 2
    const outside = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(0, outside.loops.items.len);

    // 0 is stored in every run of the outer loop
    const reset = program.extra ++ [_]u32{ 2, 1, 2 };
    var in_loop = reset;
    in_loop[1] = 2; // main body: 0, 15
    in_loop[3] = 15;
    const inside = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &in_loop);
    try std.testing.expectEqual(1, inside.loops.items.len);
}

// while (i < 3) : (i += 1) use(i);
test "a while loop that steps at the end of every run is counted" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const tags = [_]Tag{
        .alloc, .store, .block, .loop, // 0 to 3
        .block, // 4: around the check and the body
        .load, .cmp_lt, // 5, 6
        .load, .add_safe, .store, .br, // 7 to 10: step, next run
        .br, // 11: exit
        .cond_br, .repeat, // 12, 13
    };
    var data = [_]Data{
        .{ .ty = no_type },
        .{ .bin_op = .{ .lhs = inst(0), .rhs = zero } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 5 } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 7 } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 10 } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
        .{ .bin_op = .{ .lhs = inst(5), .rhs = three } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
        .{ .bin_op = .{ .lhs = inst(7), .rhs = one } },
        .{ .bin_op = .{ .lhs = inst(0), .rhs = inst(8) } },
        .{ .br = .{ .block_inst = @enumFromInt(4), .operand = .none } },
        .{ .br = .{ .block_inst = @enumFromInt(2), .operand = .none } },
        .{ .pl_op = .{ .operand = inst(6), .payload = 14 } },
        .{ .repeat = .{ .loop_inst = @enumFromInt(3) } },
    };
    const extra = [_]u32{
        1, 3, 0, 1, 2, // main body
        1, 3, // 2
        2, 4, 13, // 3
        3, 5, 6, 12, // 4
        4, 1, 0, 7, 8, 9, 10, 11, // 12
    };
    const result = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(1, result.loops.items.len);
    try std.testing.expectEqual(counted_loops.Counter{ .run_of = 3 }, result.counters.get(7).?);

    // The run ends by leaving the loop, so the step isn't followed by another run
    data[10].br.block_inst = @enumFromInt(2);
    const left = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &extra);
    try std.testing.expectEqual(0, left.loops.items.len);
}

// for (array) |item| { use(item); break; }
test "in a loop without a second run, the counter keeps its first value" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const tags = [_]Tag{ .alloc, .store, .loop, .load, .load };
    const data = [_]Data{
        .{ .ty = no_type },
        .{ .bin_op = .{ .lhs = inst(0), .rhs = zero } },
        .{ .ty_pl = .{ .ty = no_type, .payload = 6 } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
        .{ .ty_op = .{ .ty = no_type, .operand = inst(0) } },
    };
    const result = counted_loops.find(arena.allocator(), Constants{}, &tags, &data, &.{ 1, 4, 0, 1, 2, 4, 1, 3 });
    try std.testing.expectEqual(counted_loops.Counter{ .constant = 0 }, result.counters.get(3).?);
    // Other variables are left alone
    try std.testing.expectEqual(null, result.counters.get(4));
}

const thirty: Ref = .fromIntern(.u16_type);

test "a loop with more than 16 runs is found, so that it can cover a sampled array" {
    const LongConstants = struct {
        pub fn get(_: @This(), ref: Ref) ?u64 {
            return if (ref == thirty) 30 else Constants.get(.{}, ref);
        }
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var program: ForLoop = .{};
    program.data[6].bin_op.rhs = thirty;
    const result = counted_loops.find(arena.allocator(), LongConstants{}, &program.tags, &program.data, &program.extra);
    try std.testing.expectEqual(1, result.loops.items.len);
    try std.testing.expectEqual(counted_loops.Runs{ .constant = 30 }, result.loops.items[0].runs);
}
