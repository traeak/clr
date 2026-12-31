const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

// The first break can leave the block, so the second free is reported.
pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    var condition = true;
    _ = &condition;
    const value: u8 = found: {
        if (condition) break :found 2;
        const node = last.next orelse {
            allocator.destroy(pointer);
            return 1;
        };
        break :found node.value;
    };
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return value;
}
