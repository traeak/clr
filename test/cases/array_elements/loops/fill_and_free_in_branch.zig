const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var items: [2]*u8 = undefined;
    if (condition()) {
        items[0] = create(1);
        items[1] = create(2);
    } else {
        items[0] = create(3);
        items[1] = create(4);
    }
    allocator.destroy(items[0]);
    allocator.destroy(items[1]);
    return 0;
}
