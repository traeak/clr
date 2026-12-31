const std = @import("std");

const State = struct {
    item: *u8,
    index: u8,
};

fn set(state: *State) void {
    switch (state.index) {
        0 => state.index = 1,
        else => {},
    }
}

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .index = 0 };
    set(&state);
    if (state.index == 1) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
