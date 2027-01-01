const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct { p: ?*u8 };
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var l: L = .{ .p = a.create(u8) catch return 1 };
    if (l.p) |q| a.destroy(q);
    l.p = null;
    return 0;
}
