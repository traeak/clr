const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    const items = allocator.alloc(*u8, length()) catch std.process.exit(1);
    for (items) |*item| item.* = create(1);
    for (items) |item| { if (condition()) continue; allocator.destroy(item); }
    allocator.free(items);
    return 0;
}
