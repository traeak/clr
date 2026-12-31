fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var rows: [4][8]u8 = undefined;
    outer: for (&rows) |*row| {
        for (row) |*value| {
            if (condition()) continue :outer;
            value.* = 1;
        }
    }
    return rows[2][3];
}
