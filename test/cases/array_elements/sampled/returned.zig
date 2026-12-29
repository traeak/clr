const std = @import("std");
const allocator = std.heap.page_allocator;

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn make() []*u8 {
    const items = allocator.alloc(*u8, length()) catch std.process.exit(1);
    for (items) |*item| item.* = create(1);
    return items;
}

fn destroyAll(items: []*u8) void {
    for (items) |item| allocator.destroy(item);
    allocator.free(items);
}

pub fn main() u8 {
    const items = make();
    destroyAll(items);
    return 0;
}
