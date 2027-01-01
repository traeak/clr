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
    if (p) |q| {
        a.destroy(q);
    } else if (condition()) {
        return 3;
    }
    return 0;
}
