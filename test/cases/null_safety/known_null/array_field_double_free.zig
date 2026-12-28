const std = @import("std");

const Entry = struct { ptr: ?*u8, n: u8 };

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var a: [2]Entry = undefined;
    a[0].ptr = p;
    a[1].ptr = null;
    if (a[0].ptr) |x| {
        allocator.destroy(x);
        allocator.destroy(x);
    }
    return 0;
}
