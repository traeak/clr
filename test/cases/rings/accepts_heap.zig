const std = @import("std");
const Node = struct { next: ?*Node = null, prev: ?*Node = null, value: u8 = 1 };

const Ring = struct { first: *Node, last: *Node };

fn makeRing(allocator: std.mem.Allocator) Ring {
    const a = allocator.create(Node) catch unreachable;
    const b = allocator.create(Node) catch unreachable;
    a.* = .{ .value = 1 };
    b.* = .{ .value = 2 };
    a.next = b;
    b.prev = a;
    b.next = a;
    a.prev = b;
    return .{ .first = a, .last = b };
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const ring = makeRing(allocator);
    const value = ring.first.value + ring.last.value;
    allocator.destroy(ring.last);
    allocator.destroy(ring.first);
    return value;
}
