const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

pub fn main() u8 {
    const all: []*u8 = &slots;
    for (all) |*slot| slot.* = create(1);
    for (slots) |slot| allocator.destroy(slot);
    allocator.destroy(all[1]);
    return 0;
}
