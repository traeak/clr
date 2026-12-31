const Table = struct {
    count: u8,
    values: [16]u8,

    fn init(self: *Table) void {
        self.count = 16;
        for (&self.values) |*value| value.* = 1;
    }
};

pub fn main() u8 {
    var table: Table = undefined;
    table.init();
    return table.values[3];
}
