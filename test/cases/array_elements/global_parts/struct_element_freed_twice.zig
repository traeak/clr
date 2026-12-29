const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Holder = struct { item: *u8 = undefined, id: u32 = 0 };
var holders: [4]Holder = @splat(.{});

pub fn main() u8 {
    for (&holders) |*holder| holder.item = create(1);
    allocator.destroy(holders[1].item);
    for (&holders) |*holder| allocator.destroy(holder.item);
    return 0;
}
