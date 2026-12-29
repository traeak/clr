const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var slots: [5]*u8 = undefined;

pub fn main() u8 {
    const view: *const [5]*u8 = &slots;
    for (&slots) |*slot| slot.* = create(1);
    for (view) |item| allocator.destroy(item);
    return 0;
}
