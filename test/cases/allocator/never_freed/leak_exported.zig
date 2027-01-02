const std = @import("std");
const gpa = std.heap.page_allocator;
export fn load(n: usize) usize {
    var list: std.ArrayList(u8) = .empty;
    list.append(gpa, 1) catch return 0;
    return n;
}
