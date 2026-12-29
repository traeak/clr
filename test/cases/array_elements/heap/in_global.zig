const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var saved: []*u8 = &.{};
fn keep() void { saved = allocator.alloc(*u8, 2) catch std.process.exit(1); for (saved) |*item| item.* = create(1); }
pub fn main() u8 {
    keep();
    for (saved) |item| allocator.destroy(item);
    allocator.free(saved);
    return 0;
}
