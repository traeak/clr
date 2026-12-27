const std = @import("std");

pub fn main() u8 {
    var map = std.AutoHashMap(u32, u32).init(std.heap.page_allocator);
    defer map.deinit();
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        map.put(i, i) catch return 1;
    }
    return 0;
}
