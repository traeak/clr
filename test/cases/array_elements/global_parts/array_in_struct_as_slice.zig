const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const State = struct { items: [4]*u8 = undefined, count: usize = 0 };
var shared: State = .{};

fn fill(items: []*u8) void {
    for (items) |*item| item.* = create(1);
}

fn clear(items: []*u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    fill(&shared.items);
    clear(&shared.items);
    return 0;
}
