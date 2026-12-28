const std = @import("std");

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var o: ?*u8 = p;
    var q: ?*u8 = null;
    // Only the pointer changes, not what it pointed to.
    var pp: *?*u8 = &o;
    _ = .{ &o, &pp };
    pp = &q;
    if (o) |x| {
        allocator.destroy(x);
        allocator.destroy(x);
    }
    return 0;
}
