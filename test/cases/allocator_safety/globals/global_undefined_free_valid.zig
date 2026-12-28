const std = @import("std");

var slice: []u8 = undefined;
var pointer: *u8 = undefined;

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    slice = try allocator.alloc(u8, 4);
    allocator.free(slice);
    pointer = try allocator.create(u8);
    allocator.destroy(pointer);
}
