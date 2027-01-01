const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var s: ?[]u8 = null;
    if (condition()) s = a.alloc(u8, 4) catch return 1;
    return if (s) |x| @truncate(x.len) else 0;
}
