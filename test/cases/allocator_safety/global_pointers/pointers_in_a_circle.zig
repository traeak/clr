const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var a: *anyopaque = @ptrCast(&b);
var b: *anyopaque = @ptrCast(&a);

pub fn main() u8 {
    _ = &a;
    if (a == b) return 1;
    return 0;
}
