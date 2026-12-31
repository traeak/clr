const std = @import("std");

const Pair = struct {
    first: ?*u8,
    second: ?*u8,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    const pair = Pair{ .first = p, .second = null };
    if (pair.first) |first| allocator.destroy(first);
    if (pair.second) |second| allocator.destroy(second);
    return 0;
}
