const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct {
    p: ?*u8 = null,
    fn deinit(self: *L, a: std.mem.Allocator) void {
        if (self.p) |q| a.destroy(q);
    }
};
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var l: L = .{};
    defer l.deinit(a);
    if (condition()) l.p = a.create(u8) catch return 1;
    return 0;
}
