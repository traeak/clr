const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const ps = a.alloc(*u8, 5) catch return 1;
    defer a.free(ps);
    for (ps) |*e| e.* = a.create(u8) catch std.process.exit(1);
    for (ps) |p| {
        if (condition()) p.* = 1;
        a.destroy(p);
    }
    return 0;
}
