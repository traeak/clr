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
    const first = [_]*u8{ create(1), create(2) };
    const second = [_]*u8{ create(3), create(4) };
    const items: []const *u8 = if (condition()) &first else &second;
    const pointer = items[1];
    allocator.destroy(first[0]);
    allocator.destroy(first[1]);
    allocator.destroy(second[0]);
    allocator.destroy(second[1]);
    return pointer.*;
}
