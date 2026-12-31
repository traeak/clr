const std = @import("std");

const Slot = struct {
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var i: usize = 0;
    _ = &i;
    var slots = [_]Slot{ .{ .done = true }, .{ .done = true } };
    slots[i] = .{ .done = false };
    if (slots[1].done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
