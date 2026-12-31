pub fn main() u8 {
    var n: usize = 0;
    _ = &n;
    var x: [16]u8 = undefined;
    for (x[0..n]) |*w| w.* = 1;
    return x[3];
}
