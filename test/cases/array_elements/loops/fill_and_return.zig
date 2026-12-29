const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn createAll() [2]*u8 {
    var items: [2]*u8 = undefined;
    for (&items) |*item| item.* = create(1);
    return items;
}

pub fn main() u8 {
    const items = createAll();
    for (items) |item| allocator.destroy(item);
    return 0;
}
