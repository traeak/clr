const Row = struct { values: [8]u8 };

pub fn main() u8 {
    var rows: [8]Row = undefined;
    var row = &rows[0];
    for (0..8) |i| {
        row.values[i] = 1;
        row = &rows[1];
    }
    return rows[3].values[3];
}
