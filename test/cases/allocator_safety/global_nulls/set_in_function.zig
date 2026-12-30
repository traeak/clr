const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Cache = struct { item: ?*u8 = null };
var cache: Cache = .{};

fn fill() void {
    cache.item = create(1);
}

pub fn main() u8 {
    fill();
    defer allocator.destroy(cache.item.?);
    return cache.item.?.*;
}
