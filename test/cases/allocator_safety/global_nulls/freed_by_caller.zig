const std = @import("std");
const allocator = std.heap.page_allocator;

const Cache = struct { item: ?*u8 = null };
var cache: Cache = .{};

fn get() *u8 {
    return cache.item orelse {
        const item = allocator.create(u8) catch std.process.exit(1);
        cache.item = item;
        return item;
    };
}

pub fn main() u8 {
    const item = get();
    allocator.destroy(item);
    return 0;
}
