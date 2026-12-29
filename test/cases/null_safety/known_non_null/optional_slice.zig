const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const slice = allocator.alloc(u8, 2) catch return 1;
    const optional: ?[]u8 = slice;
    if (optional) |value| allocator.free(value);
    return 0;
}
