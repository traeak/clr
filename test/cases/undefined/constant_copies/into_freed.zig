const std = @import("std");

export fn copy() u8 {
    const buffer = std.heap.page_allocator.alloc(u8, 4) catch return 0;
    std.heap.page_allocator.free(buffer);
    @memcpy(buffer[0..4], "four");
    return 0;
}
