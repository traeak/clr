const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const first = [_]*u8{ create(1), create(2) };
    const second = [_]*u8{ create(3), create(4) };
    for (first, second) |a, b| {
        allocator.destroy(a);
        allocator.destroy(b);
    }
    return 0;
}
