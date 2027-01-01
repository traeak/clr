const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct { p: ?*u8 = null };
fn make(a: std.mem.Allocator) L {
    var l: L = .{};
    if (condition()) l.p = a.create(u8) catch null;
    return l;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const l = make(a);
    if (l.p) |q| a.destroy(q);
    return 0;
}
