const std = @import("std");

fn set(slice: *[]const u8) void {
    slice.* = "abc";
}

pub fn main() void {
    var slice: []const u8 = &.{};
    set(&slice);
    std.heap.page_allocator.free(slice); // ERROR: not empty any more
}
