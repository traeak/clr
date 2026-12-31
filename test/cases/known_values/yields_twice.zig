const std = @import("std");

const Iterator = struct {
    item: *u8,
    index: u8 = 0,

    fn next(self: *Iterator) ?*u8 {
        if (self.index >= 2) return null;
        self.index += 1;
        return self.item;
    }
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var iterator = Iterator{ .item = p };
    while (iterator.next()) |item| {
        allocator.destroy(item);
    }
    return 0;
}
