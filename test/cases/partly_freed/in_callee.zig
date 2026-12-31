const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn maybe(a: std.mem.Allocator, p: *u8) void {
    if (condition()) a.destroy(p);
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = a.create(u8) catch return 1;
    p.* = 1;
    maybe(a, p);
    p.* = 2;
    a.destroy(p);
    return 0;
}
