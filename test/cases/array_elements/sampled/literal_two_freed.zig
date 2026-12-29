const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const p = create(1);
    const q = create(2);
    const items = [_]*u8{ p, q, create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3), create(3) };
    _ = &items;
    allocator.destroy(p);
    allocator.destroy(q);
    return 0;
}
