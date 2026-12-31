const std = @import("std");

fn set(flag: *bool) void {
    flag.* = true;
}

fn keep(flag: *bool) void {
    flag.* = false;
}

const State = struct {
    item: *u8,
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .done = false };
    var c = true;
    _ = &c;
    const change = if (c) &set else &keep;
    change(&state.done);
    if (state.done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
