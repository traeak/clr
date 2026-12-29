const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn fill(items: []*u8) void {
    for (items) |*item| item.* = create(1);
}

fn destroyAll(items: []const *u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    var items: [3]*u8 = undefined;
    fill(&items);
    destroyAll(&items);
    return 0;
}
