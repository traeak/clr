const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const x = a.create(u8) catch return 1;
    var best: ?*u8 = null;
    if (condition()) best = x;
    if (best) |b| b.* = 1;
    a.destroy(x);
    return 0;
}
