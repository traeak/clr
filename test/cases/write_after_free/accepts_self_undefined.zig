const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct {
    p: *u8,
    fn deinit(self: *L, a: std.mem.Allocator) void {
        a.destroy(self.p);
        self.* = undefined;
    }
};
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var l: L = .{ .p = a.create(u8) catch return 1 };
    l.deinit(a);
    return 0;
}
