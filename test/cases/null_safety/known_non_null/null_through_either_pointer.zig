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
    const pointer = create(1);
    var first: ?*u8 = pointer;
    var second: ?*u8 = pointer;
    const either = if (condition()) &first else &second;
    either.* = null;
    if (first) |value| allocator.destroy(value);
    return 0;
}
