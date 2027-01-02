const std = @import("std");
const gpa = std.heap.page_allocator;
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    var list: std.ArrayList(u8) = .empty;
    list.append(arena.allocator(), 1) catch return 0;
    return 0;
}
