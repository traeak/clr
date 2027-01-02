const State = extern struct { a: i32, b: i32, c: [2]i32 };

pub fn main() u8 {
    var i: usize = 2;
    _ = &i;
    var state: State = .{ .a = 0, .b = 0, .c = .{ 0, 0 } };
    const words: [*]i32 = @ptrCast(&state);
    words[i] = 4;
    const back: *State = @ptrCast(words);
    return if (words[i] == 4 and back.b == 0) 0 else 1;
}
