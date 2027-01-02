const std = @import("std");
const gpa = std.heap.page_allocator;
fn make() ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    try list.append(gpa, 1);
    return list.toOwnedSlice(gpa);
}
pub fn main() u8 {
    const s = make() catch return 0;
    gpa.free(s);
    return 0;
}
