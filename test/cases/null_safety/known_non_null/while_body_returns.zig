const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const pointer = create(1);
    var optional: ?*u8 = pointer;
    _ = &optional;
    while (optional) |value| {
        allocator.destroy(value);
        return 0;
    }
    allocator.destroy(pointer);
    return 1;
}
