const std = @import("std");

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var slice: []u8 = try allocator.alloc(u8, 4);
    _ = &slice;
    slice = &.{}; // ERROR: nothing refers to the allocation any more
    allocator.free(slice);
}
