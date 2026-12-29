const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn destroyAll(items: []const *u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3) };
    destroyAll(items[0..2]);
    allocator.destroy(items[2]);
    return 0;
}
