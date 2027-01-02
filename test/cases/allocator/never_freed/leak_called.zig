const std = @import("std");
const gpa = std.heap.page_allocator;
fn count(n: usize) usize {
    var list: std.ArrayList(u8) = .empty;
    list.append(gpa, 1) catch return 0;
    return list.items.len + n;
}
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    return @intCast(count(n) & 1);
}
