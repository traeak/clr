pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (x[0..8]) |*w| w.* = 1;
    return x[12];
}
