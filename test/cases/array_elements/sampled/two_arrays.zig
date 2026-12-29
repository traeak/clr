const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var items: [30]*u8 = undefined;
    var other: [30]*u8 = undefined;
    for (&items, &other) |*a, *b| {
        a.* = create(1);
        b.* = create(2);
    }
    for (items, other) |a, b| {
        allocator.destroy(a);
        allocator.destroy(b);
    }
    return 0;
}
