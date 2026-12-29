const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Owner = struct { optional: ?*u8 };

pub fn main() u8 {
    const pointer = create(1);
    const owner: Owner = .{ .optional = pointer };
    if (owner.optional) |value| allocator.destroy(value);
    return 0;
}
