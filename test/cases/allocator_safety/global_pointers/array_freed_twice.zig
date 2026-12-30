const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var first: *u8 = undefined;
var second: *u8 = undefined;
var all: [2]**u8 = .{ &first, &second };

pub fn main() u8 {
    second = create(1);
    allocator.destroy(second);
    allocator.destroy(all[1].*);
    return 0;
}
