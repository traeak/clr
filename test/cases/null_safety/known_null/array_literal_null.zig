const std = @import("std");

// The null in the literal has no pointer that could be freed.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const first = allocator.create(u8) catch return 1;
    const second = allocator.create(u8) catch {
        allocator.destroy(first);
        return 2;
    };
    const items = [_]?*u8{ first, null, second };
    for (items) |item| {
        const pointer = item orelse continue;
        allocator.destroy(pointer);
    }
    return 0;
}
