const std = @import("std");

noinline fn configured() bool {
    return false;
}

pub fn main() u8 {
    var map = std.AutoHashMap(u8, u8).init(std.heap.page_allocator);
    defer map.deinit();
    if (configured()) {
        map.put(1, 2) catch return 1;
    }

    var last: u8 = undefined;
    var values = map.valueIterator();
    while (values.next()) |value| {
        last = value.*;
    }
    return last;
}
