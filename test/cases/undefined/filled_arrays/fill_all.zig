pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (&x, 0..) |*w, i| w.* = @intCast(i);
    return x[3];
}
