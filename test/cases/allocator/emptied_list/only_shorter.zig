const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var s = gpa.alloc(u8, 4) catch return 0;
    gpa.free(s);
    s.len = 2;
    gpa.free(s);
    return 0;
}
