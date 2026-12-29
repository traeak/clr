const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const State = struct { items: [4]*u8 = undefined, count: usize = 0 };
var shared: State = .{};

pub fn main() u8 {
    for (&shared.items) |*item| item.* = create(1);
    allocator.destroy(shared.items[2]);
    for (shared.items) |item| allocator.destroy(item);
    return 0;
}
