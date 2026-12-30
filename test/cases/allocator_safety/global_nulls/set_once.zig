const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Cache = struct { item: ?*u8 = null };
var cache: Cache = .{};

fn get() *u8 {
    return cache.item orelse {
        const item = create(1);
        cache.item = item;
        return item;
    };
}

pub fn main() u8 {
    get().* = 1;
    get().* = 2;
    if (cache.item) |item| allocator.destroy(item);
    return 0;
}
