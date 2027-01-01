const std = @import("std");
export fn first() void {
    const p = std.heap.page_allocator.create(u8) catch return;
    p.* = 1;
}
export fn good(x: i32) i32 {
    return x;
}
export fn second(p: ?*i32) i32 {
    return p.?.*;
}
