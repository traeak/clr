const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var items = [_]*u8{ create(1), create(2) };
    for (&items) |*item| {
        allocator.destroy(item.*);
        item.* = create(3);
    }
    return 0;
}
