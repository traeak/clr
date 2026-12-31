// Every case exits.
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

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const node = switch (first.value) {
        0 => following(&last),
        1 => last.next orelse std.process.exit(1),
        else => following(&last),
    };
    return node.value;
}
