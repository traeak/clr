const std = @import("std");

const Holder = struct { items: []const u8 };

var holder: Holder = .{ .items = &.{} };

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    if (args.skip()) holder.items = "abc";
    std.heap.page_allocator.free(holder.items); // ERROR: a literal on one path
}
