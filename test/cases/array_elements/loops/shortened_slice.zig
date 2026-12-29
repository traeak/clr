const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var array = [_]*u8{ create(1), create(2) };
    var items: []*u8 = &array;
    items.len = 1;
    for (items) |item| allocator.destroy(item);
    return 0;
}
