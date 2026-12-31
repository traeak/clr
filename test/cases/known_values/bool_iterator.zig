const std = @import("std");

const Iterator = struct {
    item: *u8,
    yielded: bool = false,

    fn next(self: *Iterator) ?*u8 {
        if (self.yielded) return null;
        self.yielded = true;
        return self.item;
    }
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var iterator = Iterator{ .item = p };
    while (iterator.next()) |item| allocator.destroy(item);
    return 0;
}
