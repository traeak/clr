const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn one() u8 {
    return 1;
}
var callback: *const fn () u8 = &one;

pub fn main() u8 {
    return callback();
}
