const Table = struct { first: u8, second: u8 };
var state: struct { table: Table, len: usize } = undefined;

fn fill(table: *Table) void {
    table.first = 1;
    table.second = 2;
}

fn sum(table: *const Table) u8 {
    return table.first + table.second;
}

pub fn main() u8 {
    fill(&state.table);
    return sum(&state.table);
}
