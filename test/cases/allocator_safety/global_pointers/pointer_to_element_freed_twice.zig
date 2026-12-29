const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [4]*u8 = undefined;
var cursor: **u8 = &slots[2];

pub fn main() u8 {
    cursor.* = create(1);
    allocator.destroy(slots[2]);
    allocator.destroy(cursor.*);
    return 0;
}
