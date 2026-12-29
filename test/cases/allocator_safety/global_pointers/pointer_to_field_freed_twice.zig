const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Holder = struct { id: u8 = 0, item: *u8 = undefined };
var holder: Holder = .{};
var cursor: **u8 = &holder.item;

pub fn main() u8 {
    cursor.* = create(1);
    allocator.destroy(holder.item);
    allocator.destroy(cursor.*);
    return 0;
}
