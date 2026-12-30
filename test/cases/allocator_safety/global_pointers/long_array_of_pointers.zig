const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

var a: *u8 = undefined;
var b: *u8 = undefined;
var all: [40]**u8 = @as([20]**u8, @splat(&a)) ++ @as([20]**u8, @splat(&b));

pub fn main() u8 {
    a = create(1);
    b = create(2);
    const value = all[30].*.*;
    allocator.destroy(a);
    allocator.destroy(b);
    return value;
}
