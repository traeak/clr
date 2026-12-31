const std = @import("std");

extern "c" fn read(fd: c_int, buffer: *anyopaque, len: usize) isize;

const State = struct {
    item: *u8,
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .done = false };
    _ = read(0, &state.done, 1);
    if (state.done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
