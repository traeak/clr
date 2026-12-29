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
    const pointer = create(1);
    const items = [_]*u8{pointer};
    destroyAll(items[0..0]);
    allocator.destroy(pointer);
    return 0;
}
