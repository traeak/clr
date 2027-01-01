const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct { p: ?*u8 = null };
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var l: L = .{};
    if (condition()) l.p = a.create(u8) catch return 1;
    if (l.p) |q| q.* = 1;
    return 0;
}
