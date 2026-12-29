const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const items = .{ create(1), create(2), create(3), create(4), create(5), create(6) };
    inline for (items) |item| allocator.destroy(item);
    allocator.destroy(items[5]);
    return 0;
}
