const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    list.append(gpa, 1) catch return 0;
    list.append(gpa, 2) catch return 0;
    const s = list.toOwnedSlice(gpa) catch return 0;
    gpa.free(s);
    return 0;
}
