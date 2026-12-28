const std = @import("std");

var global: []u8 = &.{};

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    global = try allocator.alloc(u8, 4);
    allocator.free(global);
}
