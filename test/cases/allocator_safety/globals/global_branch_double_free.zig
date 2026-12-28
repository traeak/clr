const std = @import("std");

var global: []u8 = &.{};

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.page_allocator;
    var args = init.args.iterate();
    if (args.skip()) global = try allocator.alloc(u8, 4);
    allocator.free(global);
    allocator.free(global); // ERROR: already freed
}
