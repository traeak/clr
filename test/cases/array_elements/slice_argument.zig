const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn destroyBoth(items: []const *u8) void {
    allocator.destroy(items[0]);
    allocator.destroy(items[1]);
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2) };
    destroyBoth(&items);
    return 0;
}
