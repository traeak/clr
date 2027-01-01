const std = @import("std");

fn lose(n: u32) u8 {
    const byte = std.heap.page_allocator.create(u8) catch return 1;
    byte.* = 1;
    if (n == 0) return byte.*;
    return lose(n - 1);
}
pub fn main() u8 {
    var n: u32 = 3;
    _ = &n;
    return lose(n);
}
