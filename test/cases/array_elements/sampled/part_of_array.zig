const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn freeAll(items: *[20]*u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    var items: [30]*u8 = undefined;
    for (&items) |*item| item.* = create(1);
    freeAll(items[0..20]);
    return 0;
}
