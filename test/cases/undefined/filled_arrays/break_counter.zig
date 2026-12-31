pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..16) |i| {
        if (i == 8) break;
        x[i] = 1;
    }
    return x[12];
}
