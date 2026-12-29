const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn destroy(optional: ?*u8) void {
    if (optional) |value| allocator.destroy(value);
}

pub fn main() u8 {
    const pointer = create(1);
    destroy(pointer);
    return 0;
}
