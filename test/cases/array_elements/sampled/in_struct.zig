const std = @import("std");
const allocator = std.heap.page_allocator;

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const List = struct {
    items: []*u8,

    fn init() List {
        const items = allocator.alloc(*u8, length()) catch std.process.exit(1);
        for (items) |*item| item.* = create(1);
        return .{ .items = items };
    }

    fn deinit(self: *List) void {
        for (self.items) |item| allocator.destroy(item);
        allocator.free(self.items);
    }
};

pub fn main() u8 {
    var list = List.init();
    defer list.deinit();
    return list.items[0].*;
}
