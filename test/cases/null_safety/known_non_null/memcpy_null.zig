const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const pointer = create(1);
    var items = [_]?*u8{ pointer, pointer };
    var nulls = [_]?*u8{ null, null };
    _ = &nulls;
    @memcpy(&items, &nulls);
    if (items[0]) |value| allocator.destroy(value);
    return 0;
}
