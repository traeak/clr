const std = @import("std");
const Node = struct { size: u32 };

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

fn find(node: *Node) ?u32 {
    const extra = std.heap.page_allocator.create(Node) catch return null;
    extra.* = node.*;
    switch (node.size) {
        0 => return null,
        1 => if (condition()) return 5,
        else => {},
    }
    return 7;
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const node = allocator.create(Node) catch return 1;
    defer allocator.destroy(node);
    node.* = .{ .size = 9 };
    if (condition()) node.size = 1;
    _ = find(node);
    return 0;
}
