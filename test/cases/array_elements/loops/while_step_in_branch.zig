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
    const items = [_]*u8{ create(1), create(2), create(3) };
    var i: usize = 0;
    while (i < items.len) {
        allocator.destroy(items[i]);
        if (condition()) i += 1;
        i += 1;
    }
    return 0;
}
