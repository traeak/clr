// One branch exits, the other one starts the next run.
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
    const pointer = create(1);
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        const node = if (condition()) following(&last) else continue;
        node.value = 2;
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
