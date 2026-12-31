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
    var node: ?*Node = &first;
    var total: u8 = 0;
    while (true) {
        const current = node orelse std.process.exit(1);
        if (current.value == 2) break;
        total +%= current.value;
        node = current.next;
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return total;
}
