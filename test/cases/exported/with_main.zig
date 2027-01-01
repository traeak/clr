const std = @import("std");
export fn leaky() void {
    const p = std.heap.page_allocator.create(u8) catch return;
    p.* = 1;
}
pub fn main() u8 {
    return 0;
}
