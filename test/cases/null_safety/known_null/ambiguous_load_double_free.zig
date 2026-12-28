const std = @import("std");

// CLR doesn't know which optional d points to, so the body must be analyzed.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var o: ?*u8 = null;
    var q: ?*u8 = p;
    var c = true;
    _ = .{ &o, &q, &c };
    const d = if (c) &o else &q;
    if (d.*) |_| {
        allocator.destroy(p);
        allocator.destroy(p);
    } else {
        allocator.destroy(p);
    }
    return 0;
}
