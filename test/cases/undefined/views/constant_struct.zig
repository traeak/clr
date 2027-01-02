const State = extern struct { a: i32, b: i32, c: [2]i32 };

fn words(state: *const State) [*]const i32 {
    return @ptrCast(state);
}

pub fn main() u8 {
    const zero: State = .{ .a = 0, .b = 0, .c = .{ 0, 0 } };
    var i: usize = 2;
    _ = &i;
    return if (words(&zero)[i] == 0) 0 else 1;
}
