const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn read(pointer: [*c]u8) u8 {
    const optional: ?*u8 = pointer;
    if (optional) |value| return value.*;
    const other = create(1);
    allocator.destroy(other);
    allocator.destroy(other);
    return 1;
}

pub fn main() u8 {
    return read(null);
}
