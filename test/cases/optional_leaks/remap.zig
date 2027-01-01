const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const s = a.alloc(u8, 4) catch return 1;
    const t = a.remap(s, 8) orelse {
        a.free(s);
        return 2;
    };
    t[0] = 1;
    return 0;
}
