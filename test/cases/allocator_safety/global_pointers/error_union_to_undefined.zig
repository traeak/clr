const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var number: u8 = undefined;
var cursor: anyerror!*u8 = &number;

pub fn main() u8 {
    const at = cursor catch return 0;
    return at.*;
}
