const std = @import("std");

const Iterator = struct {
    item: *u8,
    pending: bool,

    fn next(self: *Iterator) ?*u8 {
        if (!self.pending) return null;
        self.pending = false;
        return self.item;
    }
};

fn init(item: *u8) Iterator {
    return .{ .item = item, .pending = true };
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var iterator = init(p);
    while (iterator.next()) |item| allocator.destroy(item);
    return 0;
}
