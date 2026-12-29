const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Six = struct { a: *u8, b: *u8, c: *u8, d: *u8, e: *u8, f: *u8 };

pub fn main() u8 {
    const six: Six = .{
        .a = create(1),
        .b = create(2),
        .c = create(3),
        .d = create(4),
        .e = create(5),
        .f = create(6),
    };
    allocator.destroy(six.a);
    allocator.destroy(six.b);
    allocator.destroy(six.c);
    allocator.destroy(six.d);
    allocator.destroy(six.e);
    return 0;
}
