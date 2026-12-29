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
    var items: [3]*u8 = undefined;
    for (0..2) |i| items[i] = create(1);
    for (0..2) |i| allocator.destroy(items[i]);
    return items[2].*;
}
