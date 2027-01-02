const std = @import("std");
const Node = struct { next: *Node, prev: *Node, value: u8 = 1 };
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const a = allocator.create(Node) catch return 1;
    const b = allocator.create(Node) catch {
        allocator.destroy(a);
        return 1;
    };
    a.* = .{ .next = b, .prev = b };
    b.* = .{ .next = a, .prev = a };
    allocator.destroy(b);
    const value = a.next.value;
    allocator.destroy(a);
    return value;
}
