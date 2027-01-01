const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn set(p: *u8) void {
    p.* = 1;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = a.create(u8) catch return 1;
    a.destroy(p);
    set(p);
    return 0;
}
