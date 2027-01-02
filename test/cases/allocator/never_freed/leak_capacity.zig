const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var list = std.ArrayList(u8).initCapacity(gpa, 8) catch return 0;
    list.appendAssumeCapacity(1);
    return 0;
}
