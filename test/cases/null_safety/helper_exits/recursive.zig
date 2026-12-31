// The recursion ends in the branch that returns.
const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn following(node: *Node) *Node {
    return node.next orelse std.process.exit(1);
}

fn nth(node: *Node, count: u8) *Node {
    if (count == 0) return node;
    return nth(following(node), count - 1);
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const node = nth(&first, 1);
    node.value = 2;
    const pointer = create(1);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
