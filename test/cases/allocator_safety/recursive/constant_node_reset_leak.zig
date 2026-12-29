const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct {
    next: ?*Node = null,
    value: u8 = 0,
};

fn createNode() *Node {
    const node = allocator.create(Node) catch std.process.exit(1);
    node.* = .{};
    return node;
}

pub fn main() u8 {
    const first = createNode();
    first.next = createNode();
    first.* = .{};
    allocator.destroy(first);
    return 0;
}
