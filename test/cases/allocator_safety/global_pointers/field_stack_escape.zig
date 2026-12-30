const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Cursor = struct { at: **u8 };
var slot: *u8 = undefined;
var cursor: Cursor = .{ .at = &slot };

fn set() void {
    var local: u8 = 1;
    cursor.at.* = &local;
}

pub fn main() u8 {
    set();
    return slot.*;
}
