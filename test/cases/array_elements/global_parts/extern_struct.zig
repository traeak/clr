const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Pair = extern struct { id: u32 = 0, items: [2]?*u8 = .{ null, null } };
var pair: Pair = .{};

pub fn main() u8 {
    pair.items[1] = create(1);
    allocator.destroy(pair.items[1].?);
    allocator.destroy(pair.items[1].?);
    return 0;
}
