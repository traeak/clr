// The result is returned through a pointer.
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

const Large = struct { node: *Node, bytes: [64]u8 };

fn copied(node: *Node) Large {
    return .{ .node = node.next orelse std.process.exit(1), .bytes = @splat(0) };
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const large = copied(&last);
    return large.node.value;
}
