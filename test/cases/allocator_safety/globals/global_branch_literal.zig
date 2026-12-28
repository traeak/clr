const std = @import("std");

var global: []const u8 = &.{};

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    if (args.skip()) global = "abc";
    std.heap.page_allocator.free(global); // ERROR: a literal on one path
}
