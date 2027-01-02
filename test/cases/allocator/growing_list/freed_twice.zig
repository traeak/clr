const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var list: std.ArrayList(u8) = .empty;
    list.append(gpa, 1) catch return 0;
    if (n == 4) list.append(gpa, 1) catch return 0;
    const memory = list.allocatedSlice();
    gpa.free(memory);
    gpa.free(memory);
    return 0;
}
