pub fn main() u8 {
    var rows: [8][8]u8 = undefined;
    for (0..8) |i| rows[i][i] = 1;
    return rows[2][3];
}
