const std = @import("std");
const allocator = std.heap.page_allocator;

fn make() ![]*u8 {
    const items = try allocator.alloc(*u8, 2);
    errdefer allocator.free(items);
    items[0] = try allocator.create(u8);
    items[0].* = 1;
    errdefer allocator.destroy(items[0]);
    items[1] = try allocator.create(u8);
    items[1].* = 2;
    return items;
}

pub fn main() u8 {
    const items = make() catch return 1;
    for (items) |item| allocator.destroy(item);
    allocator.free(items);
    return 0;
}
