const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Pool = struct { gpa: std.mem.Allocator, slot: **u8 };
var slot: *u8 = undefined;
var pool: Pool = .{ .gpa = std.heap.page_allocator, .slot = &slot };

pub fn main() u8 {
    pool.slot.* = create(1);
    allocator.destroy(slot);
    return 0;
}
