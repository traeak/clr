const std = @import("std");

const State = struct {
    item: *u8,
    index: u8,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .index = 0 };
    while (state.index < 200) state.index += 1;
    if (state.index == 200) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
