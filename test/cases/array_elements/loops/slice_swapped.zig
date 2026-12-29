const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn destroyAll(items: []const *u8) void {
    for (items) |item| allocator.destroy(item);
}

pub fn main() u8 {
    const a = [_]*u8{ create(1), create(2) };
    const b = [_]*u8{create(3)};
    var x: []const *u8 = &a;
    var y: []const *u8 = &b;
    const t = x; x = y; y = t;
    destroyAll(x);
    destroyAll(y);
    return 0;
}
