const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    const p = a.create(u8) catch return 1;
    p.* = 0;
    while (true) {
        if (condition()) {
            a.destroy(p);
            break;
        }
        p.* +%= 1;
    }
    return 0;
}
