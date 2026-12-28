const std = @import("std");

var global: []const u8 = &.{};

fn set(allocator: std.mem.Allocator, literal: bool) !void {
    if (literal) {
        global = "abc";
        return;
    }
    global = try allocator.alloc(u8, 4);
}

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.page_allocator;
    var args = init.args.iterate();
    try set(allocator, args.skip());
    allocator.free(global);
    allocator.free(global); // ERROR: already freed if it was allocated
}
