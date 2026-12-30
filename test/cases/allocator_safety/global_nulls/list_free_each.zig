const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
var first: Node = .{ .next = &second };
var second: Node = .{ .next = &third };
var third: Node = .{};

pub fn main() u8 {
    second.item = create(1);
    third.item = create(2);
    var node: ?*Node = first.next;
    while (node) |current| {
        if (current.item) |item| allocator.destroy(item);
        current.item = null;
        node = current.next;
    }
    return 0;
}
