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
    items[1] = create(2);
    var i: usize = 1;
    _ = &i;
    const value = items[i].*;
    allocator.destroy(items[0]);
    allocator.destroy(items[1]);
    return value;
}
