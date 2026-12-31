fn fill(t: *[8]u8) void {
    for (t) |*w| w.* = 1;
}
pub fn main() u8 {
    var x: [16]u8 = undefined;
    fill(x[0..8]);
    return x[12];
}
