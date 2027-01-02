pub fn main() u8 {
    var x: u8 = 1;
    _ = &x;
    const p: [*]u8 = @ptrCast(&x);
    return (p + 1)[0];
}
