const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var grid: [3][2]*u8 = undefined;

pub fn main() u8 {
    for (&grid) |*row| for (row) |*slot| {
        slot.* = create(1);
    };
    allocator.destroy(grid[1][1]);
    allocator.destroy(grid[1][1]);
    return 0;
}
