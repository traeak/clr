const std = @import("std");

fn write(state: *State) void {
    asm volatile ("movb $1, (%[flag])"
        :
        : [flag] "r" (&state.done),
        : .{ .memory = true });
}

const State = struct {
    item: *u8,
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .done = false };
    write(&state);
    if (state.done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
