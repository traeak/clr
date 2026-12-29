const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

fn freeAll(items: []*u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    const items = allocator.alloc(*u8, length()) catch std.process.exit(1);
    for (items) |*item| item.* = create(1);
    freeAll(items[0..3]);
    allocator.free(items);
    return 0;
}
