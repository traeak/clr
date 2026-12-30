const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct { next: ?*@This() = null, item: *u8 = undefined };
var second: Node = .{};
var first: Node = .{ .next = &second };

pub fn main() u8 {
    second.item = create(1);
    allocator.destroy(second.item);
    if (first.next) |next| allocator.destroy(next.item);
    return 0;
}
