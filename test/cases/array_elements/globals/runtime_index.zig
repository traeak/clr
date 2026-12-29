const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    for (&slots) |*slot| slot.* = create(1);
    const value = slots[runtime(3)].*;
    for (&slots) |slot| allocator.destroy(slot);
    return value;
}
