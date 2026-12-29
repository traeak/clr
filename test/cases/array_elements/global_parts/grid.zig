const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var grid: [3][2]*u8 = undefined;

pub fn main() u8 {
    grid[1][1] = create(1);
    grid[1][0] = create(1);
    allocator.destroy(grid[1][1]);
    allocator.destroy(grid[1][0]);
    return 0;
}
