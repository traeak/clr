const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    list.append(gpa, 1) catch return 0;
    list.clearAndFree(gpa);
    list.append(gpa, 2) catch return 0;
    return 0;
}
