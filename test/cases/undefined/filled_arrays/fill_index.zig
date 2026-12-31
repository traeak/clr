pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..x.len) |i| x[i] = 1;
    return x[3];
}
