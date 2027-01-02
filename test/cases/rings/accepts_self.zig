const std = @import("std");
const Node = struct { next: *Node, value: u8 };
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const node = allocator.create(Node) catch return 1;
    node.* = .{ .next = node, .value = 1 };
    const value = node.next.value;
    allocator.destroy(node);
    return value;
}
