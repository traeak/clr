const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn print(node: *Node, quiet: bool) void {
    if (quiet) return;
    const following = node.next orelse std.process.exit(1);
    following.value = 2;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    print(&last, true);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
