const std = @import("std");
const gpa = std.heap.page_allocator;
fn count(a: std.mem.Allocator) usize {
    var list: std.ArrayList(u8) = .empty;
    list.append(a, 1) catch return 0;
    return list.items.len;
}
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return @intCast(count(arena.allocator()) & 1);
}
