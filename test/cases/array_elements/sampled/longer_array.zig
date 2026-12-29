const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var items: [30]*u8 = undefined;
    for (&items) |*item| item.* = create(1);
    var other: [40]*u8 = undefined;
    for (&other) |*item| item.* = create(1);
    for (items, 0..) |item, i| {
        allocator.destroy(item);
        allocator.destroy(other[i]);
    }
    return 0;
}
