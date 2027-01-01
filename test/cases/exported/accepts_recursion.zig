const std = @import("std");
const allocator = std.heap.page_allocator;
const Node = struct { left: ?*Node, right: ?*Node, value: i32 };
var areas: [32]struct { flood: i32, doors: [32]i32 } = undefined;
var root: ?*Node = null;

export fn countdown(n: u32) u32 {
    if (n == 0) return 0;
    return countdown(n - 1) + 1;
}
export fn sum(node: ?*Node) i32 {
    const current = node orelse return 0;
    return current.value + sum(current.left) + sum(current.right);
}
export fn destroy(node: *Node) void {
    if (node.left) |left| destroy(left);
    if (node.right) |right| destroy(right);
    allocator.destroy(node);
}
export fn destroyAll() void {
    if (root) |node| destroy(node);
    root = null;
}
export fn flood(area: usize, number: i32) void {
    if (areas[area].flood == number) return;
    areas[area].flood = number;
    for (areas[area].doors, 0..) |door, next| {
        if (door > 0) flood(next, number);
    }
}
export fn insert(node: *Node, new: *Node) void {
    if (new.value < node.value) {
        if (node.left) |left| insert(left, new) else node.left = new;
    } else {
        if (node.right) |right| insert(right, new) else node.right = new;
    }
}
