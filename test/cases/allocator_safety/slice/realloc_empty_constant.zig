const std = @import("std");

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var slice: []u8 = &.{};
    slice = try allocator.realloc(slice, 4);
    slice[0] = 1;
    allocator.free(slice);
}
