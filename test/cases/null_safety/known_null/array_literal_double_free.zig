const std = @import("std");

// The null in the literal must not hide what happens to the other elements.
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const first = allocator.create(u8) catch return 1;
    const items = [_]?*u8{ null, first };
    for (items) |item| {
        const pointer = item orelse continue;
        allocator.destroy(pointer);
    }
    allocator.destroy(first);
    return 0;
}
