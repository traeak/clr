const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn set(a: std.mem.Allocator, out: *?*u8) void {
    var p: ?*u8 = null;
    if (condition()) p = a.create(u8) catch null;
    out.* = p;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var p: ?*u8 = null;
    set(a, &p);
    if (p) |q| a.destroy(q);
    return 0;
}
