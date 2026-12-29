const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var items: [3]?*u8 = undefined;
    items[0] = create(1);
    items[1] = null;
    items[2] = create(3);
    for (items) |item| if (item) |pointer| allocator.destroy(pointer);
    return 0;
}
