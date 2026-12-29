const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const slot = allocator.create(*u8) catch return 1;
    slot.* = create(1);
    allocator.destroy(slot.*);
    allocator.destroy(slot);
    return 0;
}
