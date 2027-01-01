const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn make(a: std.mem.Allocator) ?*u8 {
    return a.create(u8) catch null;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = make(a);
    if (p) |q| q.* = 1;
    return 0;
}
