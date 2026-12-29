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

fn destroySome(items: []const *u8) void {
    for (items) |item| {
        if (condition()) break;
        allocator.destroy(item);
    }
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3) };
    destroySome(&items);
    return 0;
}
