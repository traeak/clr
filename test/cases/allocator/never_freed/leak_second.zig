const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var one: std.ArrayList(u8) = .empty;
    defer one.deinit(gpa);
    var two: std.ArrayList(u8) = .empty;
    one.append(gpa, 1) catch return 0;
    two.append(gpa, 1) catch return 0;
    return 0;
}
