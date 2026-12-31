fn fill(t: *[8]u8) void {
    for (t) |*w| w.* = 1;
}
pub fn main() u8 {
    var x: [4][8]u8 = undefined;
    fill(x[0][0..]);
    return x[3][3];
}
