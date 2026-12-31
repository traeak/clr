const std = @import("std");
const allocator = std.heap.page_allocator;

const State = struct { is_set: bool };

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var state: State = undefined;
    state.is_set = true;
    const pointer = allocator.create(u8) catch return 1;
    if (state.is_set) {
        a: {
            if (condition()) break :a;
            allocator.destroy(pointer);
            return 2;
        }
    }
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
