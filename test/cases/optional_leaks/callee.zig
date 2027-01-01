const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn work(a: std.mem.Allocator) void {
    var p: ?*u8 = null;
    if (condition()) p = a.create(u8) catch return;
    if (p) |q| q.* = 1;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    work(a);
    return 0;
}
