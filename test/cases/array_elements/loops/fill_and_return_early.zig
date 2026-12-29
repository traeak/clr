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
    var items: [2]*u8 = undefined;
    for (&items) |*item| item.* = create(1);
    if (condition()) return 1;
    for (items) |item| allocator.destroy(item);
    return 0;
}
