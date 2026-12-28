const std = @import("std");

var one_path: []u8 = &.{};
var both_paths: []u8 = &.{};

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.page_allocator;
    var args = init.args.iterate();
    if (args.skip()) one_path = try allocator.alloc(u8, 4);
    allocator.free(one_path);

    if (args.skip()) {
        both_paths = try allocator.alloc(u8, 4);
    } else {
        both_paths = try allocator.alloc(u8, 8);
    }
    allocator.free(both_paths);
}
