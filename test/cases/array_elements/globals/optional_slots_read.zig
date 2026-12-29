const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var cache: [5]?*u8 = @splat(null);

pub fn main() u8 {
    var sum: u8 = 0;
    for (&cache) |slot| {
        if (slot) |pointer| sum += pointer.*;
    }
    return sum;
}
