const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Entry = struct { pointer: *u8, count: u8 };

pub fn main() u8 {
    const items = [_]Entry{ .{ .pointer = create(1), .count = 1 }, .{ .pointer = create(2), .count = 2 } };
    for (items) |item| allocator.destroy(item.pointer);
    return 0;
}
