const std = @import("std");
const gpa = std.heap.page_allocator;
const S = struct { p: []u8 = &.{} };
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var s: S = .{};
    if (n == 4) s.p = gpa.alloc(u8, 9) catch return 0;
    return @intCast(n & 1);
}
