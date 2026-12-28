const std = @import("std");

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    var slice: []const u8 = undefined;
    if (args.skip()) {
        slice = &.{};
    } else {
        slice = "abc";
    }
    std.heap.page_allocator.free(slice); // ERROR: only empty on one path
}
