const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p: ?*u8 = if (condition()) (a.create(u8) catch return 1) else null;
    if (p) |q| q.* = 1;
    return 0;
}
