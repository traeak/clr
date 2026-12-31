const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn find(start: ?*Node, value: u8) ?*Node {
    var node = start;
    while (node) |current| : (node = current.next) {
        if (current.value == value) return current;
    }
    return null;
}

// The loop returns a node before it reaches the end of the list.
pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    const node = find(&first, 1) orelse {
        allocator.destroy(pointer);
        return 1;
    };
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return node.value;
}
