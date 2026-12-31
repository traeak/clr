const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    blk: {
        if (condition()) {
            const q = a.create(u8) catch return 1;
            a.destroy(q);
            break :blk;
        }
        const p = a.create(u8) catch return 1;
        p.* = 1;
    }
    return 0;
}
