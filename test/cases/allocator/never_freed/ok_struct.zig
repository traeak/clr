const std = @import("std");
const gpa = std.heap.page_allocator;
const S = struct { list: std.ArrayList(u8) = .empty };
fn make() !*S {
    const s = try gpa.create(S);
    errdefer gpa.destroy(s);
    s.* = .{};
    try s.list.append(gpa, 1);
    return s;
}
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    const s = make() catch return 0;
    s.list.deinit(gpa);
    gpa.destroy(s);
    return 0;
}
