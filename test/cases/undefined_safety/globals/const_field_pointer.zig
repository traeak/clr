const Table = struct { first: u8, second: u8 };
var state: struct { table: Table, len: usize } = .{ .table = .{ .first = 1, .second = 2 }, .len = 0 };

fn clear(table: *Table) void {
    table.first = undefined;
}

fn sum(table: *const Table) u8 {
    return table.first + table.second;
}

pub fn main() u8 {
    clear(&state.table);
    return sum(&state.table);
}
