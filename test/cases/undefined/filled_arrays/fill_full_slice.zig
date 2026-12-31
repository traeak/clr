fn fill(table: *[256]usize, value: usize) void {
    for (table) |*entry| entry.* = value;
}

pub fn main() u8 {
    var table: [256]usize = undefined;
    fill(table[0..], 4);
    return if (table[7] == 4) 0 else 1;
}
