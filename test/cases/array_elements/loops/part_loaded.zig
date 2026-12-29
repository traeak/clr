const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3) };
    const one = items[0..1].*;
    allocator.destroy(one[0]);
    allocator.destroy(items[1]);
    allocator.destroy(items[2]);
    return 0;
}
