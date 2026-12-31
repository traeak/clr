// The function only returns on the path around the branches that exit.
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

fn pick(a: *Node, b: *Node) *Node {
    if (condition()) {
        const node = if (condition()) following(b) else following(b);
        return node;
    }
    return a;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const node = pick(&first, &last);
    node.value = 2;
    const pointer = create(1);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
