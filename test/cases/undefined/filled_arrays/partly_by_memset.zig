pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..16) |_| @memset(x[0..4], 1);
    return x[12];
}
