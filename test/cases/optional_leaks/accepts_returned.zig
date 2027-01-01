const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn make(a: std.mem.Allocator) ?*u8 {
    var p: ?*u8 = null;
    if (condition()) p = a.create(u8) catch return null;
    return p;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    if (make(a)) |q| a.destroy(q);
    return 0;
}
