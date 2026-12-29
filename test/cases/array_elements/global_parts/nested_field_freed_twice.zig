const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Inner = struct { item: *u8 = undefined, id: u32 = 0 };
const Outer = struct { inner: Inner = .{}, id: u32 = 0 };
var outer: Outer = .{};

pub fn main() u8 {
    outer.inner.item = create(1);
    allocator.destroy(outer.inner.item);
    allocator.destroy(outer.inner.item);
    return 0;
}
