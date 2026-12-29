const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const names = [_][]const u8{ "a", "bc", "def" };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    allocator.free(names[runtime(1)]);
    return 0;
}
