const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

pub fn main() u8 {
    slots[1] = create(1);
    allocator.destroy(slots[1]);
    return slots[3].*;
}
