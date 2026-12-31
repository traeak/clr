const std = @import("std");

const State = struct {
    item: *u8,
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .done = false };
    var other = State{ .item = p, .done = false };
    var c = true;
    _ = &c;
    const target = if (c) &state else &other;
    target.done = true;
    if (state.done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
