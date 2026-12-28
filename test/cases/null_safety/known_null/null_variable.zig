const std = @import("std");

// The variable is null, so the body never runs.
pub fn main() u8 {
    var o: ?*u8 = null;
    _ = &o;
    if (o) |p| std.heap.page_allocator.destroy(p);
    return 0;
}
