const State = struct { a: [4]i32, b: [4]i32 };

export fn differs(from_in: ?*const State, to: *const State) bool {
    const zero: State = .{ .a = @splat(0), .b = @splat(0) };
    const from = from_in orelse &zero;
    const arrays = [_]struct { f: []const i32, t: []const i32 }{
        .{ .f = &from.a, .t = &to.a },
        .{ .f = &from.b, .t = &to.b },
    };
    for (arrays) |pair| {
        for (pair.f, pair.t) |x, y| if (x != y) return true;
    }
    return false;
}
