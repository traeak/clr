const std = @import("std");
var kept: ?*u8 = null;
export fn keepAndLose() void {
    const a = std.heap.page_allocator;
    kept = a.create(u8) catch return;
    const other = a.create(u8) catch return;
    other.* = 1;
}
