const std = @import("std");

pub fn main() u8 {
    const gpa = std.heap.page_allocator;
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    var i: usize = 0;
    var n: usize = 20;
    _ = &n;
    while (true) {
        list.append(gpa, 1) catch return 0;
        i += 1;
        if (i == n) break;
    }
    return 0;
}
