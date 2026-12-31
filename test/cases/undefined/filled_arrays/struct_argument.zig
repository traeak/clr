const Table = struct {
    values: [8]u8,
    fn init(self: *Table) void {
        for (&self.values) |*w| w.* = 1;
    }
};
pub fn main() u8 {
    var x: [4]Table = undefined;
    x[0].init();
    return x[3].values[3];
}
