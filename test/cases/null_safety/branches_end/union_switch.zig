// Every variant ends in the helper.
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

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

const Value = union(enum) { node: *Node, number: u8 };

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    var value: Value = .{ .node = &last };
    if (condition()) value = .{ .number = 3 };
    const node = switch (value) {
        .node => |n| following(n),
        .number => |n| if (n == 2) following(&last) else following(&last),
    };
    return node.value;
}
