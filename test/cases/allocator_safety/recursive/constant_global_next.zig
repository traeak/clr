const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct { next: ?*const Node = null, value: u8 = 0 };
const tail: Node = .{};

pub fn main() u8 {
    const node = allocator.create(Node) catch std.process.exit(1);
    node.* = .{ .next = &tail };
    var value: u8 = 0;
    if (node.next) |next| value = next.value;
    allocator.destroy(node);
    return value;
}
