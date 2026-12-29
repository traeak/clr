const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const table = [3]u8{ 1, 2, 3 };
var cursor: *const u8 = &table[1];

pub fn main() u8 {
    return cursor.*;
}
