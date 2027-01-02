const std = @import("std");
const State = extern struct { a: i32, b: i32 };

pub fn main() u8 {
    var i: usize = 1;
    _ = &i;
    const state = std.heap.page_allocator.create(State) catch return 1;
    state.* = .{ .a = 1, .b = 2 };
    const words: [*]i32 = @ptrCast(state);
    std.heap.page_allocator.destroy(state);
    return if (words[i] == 4) 0 else 1;
}
