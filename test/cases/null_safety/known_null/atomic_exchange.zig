const std = @import("std");

// CLR doesn't follow this write, so the body must still be analyzed.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var o: ?*u8 = null;
    _ = @cmpxchgStrong(?*u8, &o, null, p, .seq_cst, .seq_cst);
    if (o) |_| {
        allocator.destroy(p);
        allocator.destroy(p);
    } else {
        allocator.destroy(p);
    }
    return 0;
}
