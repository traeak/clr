const std = @import("std");

const Pair = struct {
    first: *u8,
    second: ?*u8,
};

fn setSecond(pair: *Pair) void {
    pair.second = pair.first;
}

// The field starts as null, but isn't null anymore when it is freed.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var pair = Pair{ .first = p, .second = null };
    setSecond(&pair);
    allocator.destroy(p);
    if (pair.second) |second| allocator.destroy(second);
    return 0;
}
