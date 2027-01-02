const State = extern struct { a: i32, b: i32 };

fn words(state: *const State) [*]const i32 {
    return @ptrCast(state);
}

fn sum(from_in: ?*const State, i: usize) i32 {
    const zero: State = .{ .a = 0, .b = 0 };
    const from = from_in orelse &zero;
    const f = words(from);
    return f[i];
}

pub fn main() u8 {
    var i: usize = 1;
    _ = &i;
    var state: ?State = .{ .a = 1, .b = 2 };
    _ = &state;
    return if (sum(if (state) |*s| s else null, i) == 2) 0 else 1;
}
