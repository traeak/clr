const std = @import("std");
const gpa = std.heap.page_allocator;
const P = struct {
    arena: std.heap.ArenaAllocator,
    fn count(p: *P) usize {
        var list: std.ArrayList(u8) = .empty;
        list.append(p.arena.allocator(), 1) catch return 0;
        return list.items.len;
    }
};
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var p: P = .{ .arena = .init(gpa) };
    defer p.arena.deinit();
    return @intCast(p.count() & 1);
}
