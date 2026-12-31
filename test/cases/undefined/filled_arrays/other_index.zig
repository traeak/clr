pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..16) |i| x[i / 2] = 1;
    return x[12];
}
