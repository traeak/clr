const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [4]*u8 = undefined;
var cursor: **u8 = &slots[2];

fn set() void {
    var local: u8 = 1;
    cursor.* = &local;
}

pub fn main() u8 {
    set();
    return slots[2].*;
}
