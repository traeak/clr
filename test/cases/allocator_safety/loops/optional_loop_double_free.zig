const std = @import("std");

var calls: u8 = 0;
var sink: u8 = 0;

fn next() ?u8 {
    calls +%= 1;
    if (calls > 2) return null;
    return calls;
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const ptr = allocator.create(u8) catch return 1;
    ptr.* = 1;
    while (next()) |value| {
        sink = value;
        allocator.destroy(ptr);
    }
    return 0;
}
