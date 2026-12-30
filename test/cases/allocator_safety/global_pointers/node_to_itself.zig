const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct { next: *@This(), value: u8 = 1 };
var node: Node = .{ .next = &node };

pub fn main() u8 {
    return node.next.value;
}
