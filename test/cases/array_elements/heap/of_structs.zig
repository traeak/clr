const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Box = struct { p: *u8, n: u8 };
pub fn main() u8 {
    const items = allocator.alloc(Box, 2) catch return 1;
    for (items) |*item| item.* = .{ .p = create(1), .n = 1 };
    for (items) |item| allocator.destroy(item.p);
    allocator.free(items);
    return 0;
}
