const std = @import("std");

// Setting one element to null must not make the others null.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var a: [2]?*u8 = undefined;
    a[0] = p;
    a[1] = null;
    if (a[0]) |x| x.* = 2;
    allocator.destroy(p);
    return 0;
}
