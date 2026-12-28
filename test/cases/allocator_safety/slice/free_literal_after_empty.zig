const std = @import("std");

pub fn main() void {
    var slice: []const u8 = &.{};
    _ = &slice;
    slice = "abc";
    std.heap.page_allocator.free(slice); // ERROR: not empty any more
}
