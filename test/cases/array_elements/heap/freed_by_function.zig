const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn destroyAll(items: []*u8) void { for (items) |item| allocator.destroy(item); }
pub fn main() u8 {
    const items = allocator.alloc(*u8, 4) catch return 1;
    for (items) |*item| item.* = create(1);
    destroyAll(items);
    allocator.free(items);
    return 0;
}
