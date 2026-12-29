const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Holder = struct {
    item: ?*u8 = null,
    value: u8 = 0,
};

pub fn main() u8 {
    const holder = allocator.create(Holder) catch std.process.exit(1);
    defer allocator.destroy(holder);
    holder.* = .{};
    const item = holder.item;
    return item.?.*;
}
