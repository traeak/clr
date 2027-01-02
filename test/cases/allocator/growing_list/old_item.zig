const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    list.append(gpa, 1) catch return 0;
    const first = &list.items[0];
    if (n == 4) list.append(gpa, 1) catch return 0;
    return first.*;
}
