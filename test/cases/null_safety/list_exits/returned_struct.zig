const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
const Result = struct { item: *u8, values: [4]u64 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn make(node: *Node) ?Result {
    const item = create(1);
    const next = node.next orelse {
        allocator.destroy(item);
        return null;
    };
    return .{ .item = item, .values = .{ next.value, 0, 0, 0 } };
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const result = make(&last) orelse return 0;
    allocator.destroy(result.item);
    return 0;
}
