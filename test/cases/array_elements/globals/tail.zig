const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var x: u8 = 0;
var slots = [_]*u8{ &x, &x, &x };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var sum: u8 = 0;
    for (slots[runtime(1)..]) |slot| sum += slot.*;
    return sum;
}
