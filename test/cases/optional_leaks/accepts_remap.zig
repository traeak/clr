const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const s = a.alloc(u8, 4) catch return 1;
    const t = a.remap(s, 8) orelse s;
    a.free(t);
    return 0;
}
