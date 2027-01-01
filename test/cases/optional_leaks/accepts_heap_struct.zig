const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct { p: ?*u8 };
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const l = a.create(L) catch return 1;
    defer a.destroy(l);
    l.p = null;
    l.p = a.create(u8) catch null;
    defer if (l.p) |q| a.destroy(q);
    return 0;
}
