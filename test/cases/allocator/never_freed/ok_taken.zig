const std = @import("std");
const gpa = std.heap.page_allocator;
const Buf = struct {
    items: []u8 = &.{},
    fn add(b: *Buf) !void {
        const new = try gpa.alloc(u8, b.items.len + 1);
        gpa.free(b.items);
        b.items = new;
    }
    fn take(b: *Buf) []u8 {
        const s = b.items;
        b.items = &.{};
        return s;
    }
};
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var b: Buf = .{};
    b.add() catch return 0;
    const s = b.take();
    gpa.free(s);
    return 0;
}
