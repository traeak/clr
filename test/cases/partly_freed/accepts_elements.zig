const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var ps: [40]?*u8 = undefined;
    for (&ps) |*e| e.* = a.create(u8) catch null;
    for (&ps) |*e| {
        if (condition()) {
            if (e.*) |q| a.destroy(q);
            e.* = null;
        }
    }
    for (ps) |e| if (e) |q| a.destroy(q);
    return 0;
}
