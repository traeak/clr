const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Inner = struct { at: **u8 };
const Outer = struct { a: Inner, b: Inner };
var first: *u8 = undefined;
var second: *u8 = undefined;
var outer: Outer = .{ .a = .{ .at = &first }, .b = .{ .at = &second } };

pub fn main() u8 {
    outer.a.at.* = create(1);
    allocator.destroy(first);
    return 0;
}
