// Both branches can go on after a block, although each has a path that exits.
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
    if (condition()) {
        a: {
            if (condition()) break :a;
            std.process.exit(1);
        }
    } else {
        b: {
            if (condition()) break :b;
            std.process.exit(2);
        }
    }
    const pointer = create(1);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
