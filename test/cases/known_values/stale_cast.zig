const std = @import("std");

const State = struct {
    item: *u8,
    index: u16,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .index = 256 };
    const low_byte: *u8 = @ptrCast(&state.index);
    low_byte.* = 1;
    if (state.index != 1) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
