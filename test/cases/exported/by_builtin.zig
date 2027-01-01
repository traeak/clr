const std = @import("std");
fn hidden() callconv(.c) void {
    const p = std.heap.page_allocator.create(u8) catch return;
    p.* = 1;
}
comptime {
    @export(&hidden, .{ .name = "shown" });
}
