const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

pub fn main() u8 {
    const items = allocator.alloc(*u8, length()) catch std.process.exit(1);
    const other = allocator.alloc(*u8, length()) catch std.process.exit(1);
    for (items, other) |*a, *b| { a.* = create(1); b.* = create(2); }
    for (items, other) |a, b| { allocator.destroy(a); allocator.destroy(b); }
    allocator.free(other);
    allocator.free(items);
    return 0;
}
