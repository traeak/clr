const State = extern struct { a: i32, b: i32, c: [2]i32 };

fn words(state: *const State) [*]const i32 {
    return @ptrCast(state);
}

export fn same(from_in: ?*const State, to: *const State, i: usize) bool {
    const zero: State = .{ .a = 0, .b = 0, .c = .{ 0, 0 } };
    const from = from_in orelse &zero;
    return words(from)[i & 3] == words(to)[i & 3];
}
