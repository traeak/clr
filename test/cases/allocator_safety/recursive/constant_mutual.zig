const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Owner = struct { item: ?*Item = null, id: u8 = 0 };
const Item = struct { owner: ?*Owner = null, id: u8 = 0 };

pub fn main() u8 {
    const owner = allocator.create(Owner) catch std.process.exit(1);
    defer allocator.destroy(owner);
    owner.* = .{};
    const item = allocator.create(Item) catch std.process.exit(1);
    defer allocator.destroy(item);
    item.* = .{};
    owner.item = item;
    item.owner = owner;
    return owner.id;
}
