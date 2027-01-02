const std = @import("std");
const Pair = struct { f: *u8, n: u8 };

pub fn main() u8 {
    var local: u8 = 1;
    var number: u8 = 4;
    _ = &number;
    const heap = std.heap.page_allocator.create(u8) catch return 0;
    heap.* = 3;
    const either = if (number == 4) heap else &local;
    const pair: Pair = .{ .f = either, .n = number };
    std.heap.page_allocator.destroy(heap);
    return pair.f.*;
}
