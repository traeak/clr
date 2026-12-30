const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slot: *u8 = undefined;
var cursor: ?**u8 = &slot;

pub fn main() u8 {
    slot = create(1);
    allocator.destroy(slot);
    if (cursor) |at| allocator.destroy(at.*);
    return 0;
}
