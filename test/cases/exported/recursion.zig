const std = @import("std");
const allocator = std.heap.page_allocator;
const Node = struct { next: ?*Node, value: i32 };

export fn destroyTwice(node: *Node) void {
    if (node.next) |next| {
        destroyTwice(next);
        allocator.destroy(next);
    }
    allocator.destroy(node);
}
export fn lose(n: u32) i32 {
    const node = allocator.create(Node) catch return 1;
    node.* = .{ .next = null, .value = 1 };
    if (n == 0) return node.value;
    return lose(n - 1);
}
