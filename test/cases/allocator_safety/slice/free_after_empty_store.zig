const std = @import("std");

const Writer = struct { buffer: []u8 };

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    var writer: Writer = .{ .buffer = try allocator.alloc(u8, 4) };
    const old = writer.buffer;
    writer.buffer = &.{};
    allocator.free(old);
    allocator.free(writer.buffer);
}
