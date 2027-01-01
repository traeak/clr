const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var p: ?*u8 = null;
    if (condition()) p = a.create(u8) catch return 1;
    const x = a.create(u8) catch std.process.exit(1);
    if (p) |q| a.destroy(q);
    x.* = 1;
    return 0;
}
