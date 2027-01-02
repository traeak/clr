const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var list: std.ArrayList(u8) = .empty;
    for (0..n) |_| list.append(gpa, 1) catch return 0;
    return 0;
}
