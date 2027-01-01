const std = @import("std");
const allocator = std.heap.page_allocator;
const Node = struct { left: ?*Node = null, right: ?*Node = null };

fn destroy(node: *Node) void {
    if (node.left) |left| destroy(left);
    allocator.destroy(node);
}
pub fn main() u8 {
    const leaf = allocator.create(Node) catch return 1;
    leaf.* = .{};
    const root = allocator.create(Node) catch {
        allocator.destroy(leaf);
        return 1;
    };
    root.* = .{ .right = leaf };
    destroy(root);
    return 0;
}
