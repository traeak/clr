const std = @import("std");

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const first = allocator.create(u8) catch return 1;
    const second = allocator.create(u8) catch {
        allocator.destroy(first);
        return 2;
    };
    var count: usize = 3;
    _ = &count;
    const values = [_]?*u8{ first, null, second };
    for (values[0..count]) |maybe_pointer| {
        const pointer = maybe_pointer orelse continue;
        allocator.destroy(pointer);
        allocator.destroy(pointer);
    }
    return 0;
}
