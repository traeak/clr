const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2) };
    const tail = items[1..];
    allocator.destroy(tail[0]);
    allocator.destroy(items[1]);
    allocator.destroy(items[0]);
    return 0;
}
