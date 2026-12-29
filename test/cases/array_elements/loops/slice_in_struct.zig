const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const List = struct {
    items: []const *u8,

    fn deinit(self: *const List) void {
        for (self.items) |item| allocator.destroy(item);
    }
};

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3) };
    const list: List = .{ .items = &items };
    list.deinit();
    return 0;
}
