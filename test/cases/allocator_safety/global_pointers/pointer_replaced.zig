const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var bytes: [4]u8 = @splat(0);
var cursor: *u8 = &bytes[2];

pub fn main() u8 {
    cursor = &bytes[1];
    cursor.* = 1;
    return bytes[1];
}
