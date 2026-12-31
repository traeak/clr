const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var p = a.create(u8) catch return 1;
    p.* = 1;
    if (condition()) {
        a.destroy(p);
        p = a.create(u8) catch return 1;
        p.* = 2;
    }
    p.* = 3;
    a.destroy(p);
    return 0;
}
