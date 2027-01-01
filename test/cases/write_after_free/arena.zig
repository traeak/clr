const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    const p = arena.allocator().create(u8) catch return 1;
    arena.deinit();
    p.* = 1;
    return 0;
}
