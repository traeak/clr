const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

fn unset() void {
    allocator.destroy(slots[3]);
}

fn all() void {
    for (&slots) |*slot| slot.* = create(1);
}

fn none() void {
    for (slots) |slot| allocator.destroy(slot);
}

pub fn main() u8 {
    all();
    unset();
    none();
    return 0;
}
