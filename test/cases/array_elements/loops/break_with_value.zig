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
    const items = [_]*u8{ create(1), create(2), create(3) };
    const found: ?*u8 = for (items) |item| { if (item.* == 2) break item; } else null;
    const value = if (found) |f| f.* else 0;
    for (items) |item| allocator.destroy(item);
    return value;
}
