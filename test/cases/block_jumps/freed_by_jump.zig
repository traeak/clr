const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = a.create(u8) catch return 1;
    p.* = 1;
    blk: {
        if (condition()) {
            a.destroy(p);
            break :blk;
        }
        p.* = 2;
    }
    const r = p.*;
    return r;
}
