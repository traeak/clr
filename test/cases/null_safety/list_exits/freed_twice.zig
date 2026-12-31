const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    first.item = pointer;
    last.item = pointer;
    var node: ?*Node = &first;
    while (true) {
        const current = node orelse break;
        if (current.item) |item| allocator.destroy(item);
        node = current.next;
    }
    return 0;
}
