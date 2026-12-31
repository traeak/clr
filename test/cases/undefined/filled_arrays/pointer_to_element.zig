pub fn main() u8 {
    var x: [16]u8 = undefined;
    const first = &x[0];
    for (0..16) |_| first.* = 1;
    return x[3];
}
