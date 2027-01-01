const std = @import("std");

fn free(byte: *u8, n: u32) void {
    std.heap.page_allocator.destroy(byte);
    if (n == 0) return;
    free(byte, n - 1);
}
pub fn main() u8 {
    var n: u32 = 3;
    _ = &n;
    const byte = std.heap.page_allocator.create(u8) catch return 1;
    free(byte, n);
    return 0;
}
