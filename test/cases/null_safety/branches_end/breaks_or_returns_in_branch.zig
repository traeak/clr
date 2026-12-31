const std = @import("std");
const allocator = std.heap.page_allocator;

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    const pointer = allocator.create(u8) catch return 1;
    if (condition()) {
        a: {
            if (condition()) break :a;
            allocator.destroy(pointer);
            return 2;
        }
    } else {
        allocator.destroy(pointer);
        return 3;
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
