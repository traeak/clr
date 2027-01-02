fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

const std = @import("std");
pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    var i: usize = 0;
    while (i < 7) : (i += 2) buffer[i] = 1;
    const p = std.heap.page_allocator.create(u8) catch return 0;
    p.* = buffer[2];
    return p.*;
}
