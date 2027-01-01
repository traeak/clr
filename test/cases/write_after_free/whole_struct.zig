const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const T = struct { x: u8, y: u8 };
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = a.create(T) catch return 1;
    a.destroy(p);
    p.* = .{ .x = 1, .y = 2 };
    return 0;
}
