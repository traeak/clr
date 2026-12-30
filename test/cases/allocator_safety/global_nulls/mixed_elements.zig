var a: u8 = 1;
var b: u8 = 2;
const Table = struct { slots: [3]?*u8 };
var table: Table = .{ .slots = .{ &a, null, &b } };

pub fn main() u8 {
    var total: u8 = 0;
    for (table.slots) |slot| {
        if (slot) |pointer| total +%= pointer.*;
    }
    return total + table.slots[2].?.*;
}
