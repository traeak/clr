const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const s = a.alloc(u8, 4) catch return 1;
    @memset(s, 0);
    if (condition()) a.free(s);
    s[1] = 2;
    a.free(s);
    return 0;
}
