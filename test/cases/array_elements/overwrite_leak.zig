const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var items: [2]*u8 = undefined;
    items[0] = create(1);
    items[0] = create(2);
    items[1] = create(3);
    allocator.destroy(items[0]);
    allocator.destroy(items[1]);
    return 0;
}
