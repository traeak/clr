const std = @import("std");
const S = struct { a: u32, b: u32 };
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const s = allocator.create(S) catch return 1;
    s.* = .{ .a = 1, .b = 2 };
    const many: [*]u32 = @ptrCast(s);
    allocator.free(many[0..2]);
    return 0;
}
