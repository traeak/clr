const std = @import("std");
const allocator = std.heap.page_allocator;
const Pair = struct { first: ?*u8 = null, second: ?*u8 = null };
var global: Pair = .{};

fn free(pair: *Pair) void {
    if (pair.first) |first| allocator.destroy(first);
    if (pair.second) |second| allocator.destroy(second);
}
pub fn main() u8 {
    var pair: Pair = .{};
    free(&pair);
    free(&global);
    return 0;
}
