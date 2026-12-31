const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var p = a.create(u8) catch return 1;
    for (0..5) |_| {
        if (condition()) {
            const n = a.create(u8) catch break;
            a.destroy(p);
            p = n;
        }
        p.* = 1;
    }
    a.destroy(p);
    return 0;
}
