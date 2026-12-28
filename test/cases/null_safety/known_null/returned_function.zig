const std = @import("std");

fn use(_: *u8) void {}

fn f(c: bool) ?*const fn (*u8) void {
    if (c) return &use;
    return null;
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    p.* = 1;
    var c = true;
    _ = &c;
    if (f(c)) |_| {
        allocator.destroy(p);
        allocator.destroy(p);
    } else {
        allocator.destroy(p);
    }
    return 0;
}
