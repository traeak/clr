const std = @import("std");

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var source: []const u8 = "abcd";
    _ = &source;
    const copy = try allocator.alloc(u8, source.len);
    @memcpy(copy, source); // ERROR: the copy is never freed
}
