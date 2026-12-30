const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const List = struct { items: []*u8, len: usize = 0 };
var slots: [4]*u8 = undefined;
var list: List = .{ .items = &slots };

pub fn main() u8 {
    list.items[0] = create(1);
    allocator.destroy(slots[0]);
    return 0;
}
