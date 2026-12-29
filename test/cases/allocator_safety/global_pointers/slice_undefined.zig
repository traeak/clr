const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var bytes: [8]u8 = undefined;
var part: []u8 = bytes[2..4];

pub fn main() u8 {
    return part[1];
}
