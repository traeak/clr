pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (&x) |*w| w.* = 1;
    return x[3];
}
