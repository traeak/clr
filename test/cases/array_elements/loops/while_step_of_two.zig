const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3), create(4) };
    var i: usize = 0;
    while (i < items.len) : (i += 2) allocator.destroy(items[i]);
    return 0;
}
