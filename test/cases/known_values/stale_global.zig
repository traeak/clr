const std = @import("std");

var unused = false;
var flag: *bool = &unused;

fn set() void {
    var c = true;
    _ = &c;
    if (c) {
        flag.* = true;
        return;
    }
    flag = &unused;
}

const State = struct {
    item: *u8,
    done: bool,
};

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const p = allocator.create(u8) catch return 1;
    var state = State{ .item = p, .done = false };
    flag = &state.done;
    set();
    if (state.done) {
        allocator.destroy(p);
        allocator.destroy(p);
    } else allocator.destroy(p);
    return 0;
}
