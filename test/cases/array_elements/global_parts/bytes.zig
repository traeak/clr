const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var bytes: [5]u8 = undefined;

pub fn main() u8 {
    bytes[3] = 1;
    return bytes[3];
}
