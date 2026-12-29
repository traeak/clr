const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const pointer = create(1);
    var items: [2]*u8 = undefined;
    for (&items) |*item| item.* = pointer;
    const value = items[1].*;
    allocator.destroy(pointer);
    return value;
}
