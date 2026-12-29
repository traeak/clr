const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

fn set() void {
    var value: u8 = 1;
    for (&slots) |*slot| slot.* = &value;
}

pub fn main() u8 {
    set();
    return slots[3].*;
}
