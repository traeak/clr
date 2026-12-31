// The helper returns without a safety check.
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

fn plain(node: *Node) u8 {
    @setRuntimeSafety(false);
    if (node.value == 9) std.process.exit(1);
    return node.value;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const value = plain(&first);
    const pointer = create(value);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
