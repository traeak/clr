const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p: ?*u8 = null;
    if (condition()) p = a.create(u8) catch return 1;
    if (p) |q| q.* = 1;
    return 0;
}
