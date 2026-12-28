const std = @import("std");

// CLR doesn't follow this write, so the body must still be analyzed.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var a: [2]?*u8 = .{ p, p };
    _ = &a;
    var o: [2]?*u8 = .{ null, null };
    @memcpy(o[0..], a[0..]);
    if (o[0]) |_| {
        allocator.destroy(p);
        allocator.destroy(p);
    } else {
        allocator.destroy(p);
    }
    return 0;
}
