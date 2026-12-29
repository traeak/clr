const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var s: [2]*u8 = undefined;
    if (condition()) { s[0] = create(1); s[1] = create(2); } else { s[0] = create(3); s[1] = create(2); }
    return 0;
}
