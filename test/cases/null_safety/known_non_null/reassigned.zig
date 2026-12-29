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

fn maybe(pointer: *u8) ?*u8 {
    return if (condition()) pointer else null;
}

pub fn main() u8 {
    const pointer = create(1);
    var optional: ?*u8 = pointer;
    optional = maybe(pointer);
    if (optional) |value| allocator.destroy(value);
    return 0;
}
