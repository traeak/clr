const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [4]*u8 = undefined;
var all: []*u8 = &slots;

pub fn main() u8 {
    for (all) |*slot| slot.* = create(1);
    allocator.destroy(slots[1]);
    for (all) |slot| allocator.destroy(slot);
    return 0;
}
