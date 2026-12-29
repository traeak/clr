const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    const grid = [_][2]*u8{ .{ create(1), create(2) }, .{ create(3), create(4) } };
    var n: u8 = 0;
    outer: for (grid) |row| { for (row) |item| { if (item.* == 2) continue :outer; n +%= 1; } }
    for (grid) |row| { for (row) |item| allocator.destroy(item); }
    return n;
}
