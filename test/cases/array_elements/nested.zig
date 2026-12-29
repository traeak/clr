const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const grid = [_][2]*u8{ .{ create(1), create(2) }, .{ create(3), create(4) } };
    allocator.destroy(grid[0][0]);
    allocator.destroy(grid[0][1]);
    allocator.destroy(grid[1][0]);
    allocator.destroy(grid[1][1]);
    return 0;
}
