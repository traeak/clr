const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var array = [_]*u8{ create(1), create(2), create(3) };
    var items: []*u8 = &array;
    if (condition()) items = array[0..1];
    for (items) |item| allocator.destroy(item);
    return 0;
}
