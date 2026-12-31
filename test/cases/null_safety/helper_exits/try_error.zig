// The helper can return the error of a failed `try`.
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

fn check(value: u8) error{Zero}!void {
    if (value == 0) return error.Zero;
}

fn checked(node: *Node, value: u8) error{Zero}!*Node {
    try check(value);
    return node.next orelse std.process.exit(1);
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const node = checked(&last, 0) catch &first;
    node.value = 2;
    const pointer = create(1);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
