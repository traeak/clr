const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    for (0..3) |_| {
        const p = a.create(u8) catch return 1;
        if (condition()) {
            a.destroy(p);
            continue;
        }
        p.* = 1;
        a.destroy(p);
    }
    return 0;
}
