const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const L = struct {
    p: ?*u8 = null,
    fn init(self: *L, a: std.mem.Allocator) !void {
        self.p = try a.create(u8);
    }
    fn deinit(self: *L, a: std.mem.Allocator) void {
        if (self.p) |q| a.destroy(q);
    }
};
pub fn main() !u8 {
    const a = std.heap.page_allocator;
    var l: L = .{};
    try l.init(a);
    l.p.?.* = 1;
    l.deinit(a);
    return 0;
}
