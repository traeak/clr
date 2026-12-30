const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Node = struct { next: ?*@This() = null, value: u8 = 1 };
var second: Node = .{ .next = &first };
var first: Node = .{ .next = &second };

pub fn main() u8 {
    if (first.next) |next| return next.value;
    return 0;
}
