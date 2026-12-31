pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..16) |_| x[0] = 1;
    return x[3];
}
