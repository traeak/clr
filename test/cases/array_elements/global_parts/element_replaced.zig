const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

pub fn main() u8 {
    for (&slots) |*slot| slot.* = create(1);
    allocator.destroy(slots[3]);
    slots[3] = create(2);
    for (slots) |slot| allocator.destroy(slot);
    return 0;
}
