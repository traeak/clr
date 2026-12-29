const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const items = allocator.alloc(*u8, 2) catch return 1;
    for (items) |*item| item.* = create(1);
    const first = items[0];
    const second = items[1];
    allocator.free(items);
    allocator.destroy(first);
    allocator.destroy(second);
    return 0;
}
