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
    var total: u8 = 0;
    var i: u8 = 0;
    outer: while (i < 3) : (i += 1) {
        while (true) {
            const node = last.next orelse break :outer;
            total +%= node.value;
        }
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return total;
}
