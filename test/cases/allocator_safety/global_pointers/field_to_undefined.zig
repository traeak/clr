const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Cursor = struct { id: u8 = 0, at: *u8 };
var bytes: [4]u8 = undefined;
var cursor: Cursor = .{ .at = &bytes[2] };

pub fn main() u8 {
    return cursor.at.*;
}
