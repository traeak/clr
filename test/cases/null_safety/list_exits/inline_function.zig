const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

inline fn valueOf(node: ?*Node) u8 {
    const current = node orelse return 0;
    return current.value;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    const total = valueOf(last.next);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return total;
}
