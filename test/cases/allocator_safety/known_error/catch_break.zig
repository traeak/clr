const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn fail() !u8 {
    return error.Failed;
}

pub fn main() u8 {
    const pointer = create(1);
    var total: u8 = 0;
    while (true) {
        const v = fail() catch break;
        total +%= v;
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return total;
}
