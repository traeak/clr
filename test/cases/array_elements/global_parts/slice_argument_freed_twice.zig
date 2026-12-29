const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

fn fill(items: []*u8) void {
    for (items) |*item| item.* = create(1);
}

fn clear(items: []*u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    fill(&slots);
    clear(&slots);
    clear(&slots);
    return 0;
}
