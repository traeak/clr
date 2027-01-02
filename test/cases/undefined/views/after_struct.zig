const S = struct { a: u32, b: u32 };
pub fn main() u8 {
    var s: S = .{ .a = 1, .b = 2 };
    _ = &s;
    const many: [*]S = @ptrCast(&s);
    return if ((many + 1)[0].a == 1) 0 else 1;
}
