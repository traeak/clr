const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn freeAll(items: *const [2]*u8) void { for (items) |item| allocator.destroy(item); }
pub fn main() u8 {
    const grid = [_][2]*u8{ .{ create(1), create(2) }, .{ create(3), create(4) } };
    for (&grid) |*row| freeAll(row);
    return 0;
}
