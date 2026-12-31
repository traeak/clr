pub fn main() u8 {
    var rows: [4][8]u8 = undefined;
    for (&rows) |*row| {
        for (row) |*value| value.* = 1;
    }
    return rows[2][3];
}
