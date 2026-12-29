const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Table = struct {
    slots: [32]*u8,

    fn deinit(self: *Table) void {
        for (self.slots) |slot| allocator.destroy(slot);
    }
};

pub fn main() u8 {
    var table: Table = undefined;
    for (&table.slots) |*slot| slot.* = create(1);
    table.deinit();
    return 0;
}
