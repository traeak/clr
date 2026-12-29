const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Point = struct { x: u8, y: u8 };
var point: Point = undefined;
var cursor: *const Point = &point;

fn sum(item: *const Point) u8 {
    return item.x + item.y;
}

pub fn main() u8 {
    point = .{ .x = 1, .y = 2 };
    return cursor.y + sum(&point);
}
