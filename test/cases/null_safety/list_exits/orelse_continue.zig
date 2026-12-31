const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

// Only the rest of the loop body is skipped, so the second free is reported.
pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    var total: u8 = 0;
    var i: u8 = 0;
    while (i < 3) : (i += 1) {
        const node = last.next orelse continue;
        total +%= node.value;
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return total;
}
