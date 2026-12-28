const std = @import("std");

pub fn main() u8 {
    const allocator = std.heap.page_allocator;

    // dupeSentinel creates a null-terminated copy
    const original: []const u8 = "hello";
    const duped = allocator.dupeSentinel(u8, original, 0) catch return 1;

    // dupeSentinel returns [:0]u8 - sentinel-terminated slice
    // Modify the copy
    duped[0] = 'H';

    // Free the duplicated slice
    allocator.free(duped);

    return 0;
}
