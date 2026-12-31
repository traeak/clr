pub fn main() u8 {
    var rows: [4][8]u8 = undefined;
    for (0..2) |i| {
        for (&rows[i]) |*value| value.* = 1;
    }
    return rows[3][3];
}
