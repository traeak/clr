const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const Node = struct { next: ?*Node, value: u8 };
pub fn main() u8 {
    const a = std.heap.page_allocator;
    var head: ?*Node = null;
    for (0..3) |_| {
        const n = a.create(Node) catch std.process.exit(1);
        n.* = .{ .next = head, .value = 1 };
        head = n;
    }
    while (head) |n| {
        head = n.next;
        a.destroy(n);
    }
    return 0;
}
