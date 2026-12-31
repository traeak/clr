const std = @import("std");

const Iterator = struct {
    first: *u8,
    second: *u8,
    index: usize = 0,

    fn next(self: *Iterator) ?*u8 {
        if (self.index >= 2) return null;
        defer self.index += 1;
        if (self.index == 0) return self.first;
        return self.second;
    }
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const first = allocator.create(u8) catch return 1;
    const second = allocator.create(u8) catch {
        allocator.destroy(first);
        return 2;
    };
    var iterator = Iterator{ .first = first, .second = second };
    while (iterator.next()) |item| allocator.destroy(item);
    return 0;
}
