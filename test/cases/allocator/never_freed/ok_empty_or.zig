const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var p: []u8 = &.{};
    if (n == 4) p = gpa.alloc(u8, 9) catch return 0;
    defer if (p.len != 0) gpa.free(p);
    return 0;
}
