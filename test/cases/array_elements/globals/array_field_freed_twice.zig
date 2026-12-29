const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const State = struct { slots: [5]*u8, used: u8 };
var state: State = undefined;

pub fn main() u8 {
    for (&state.slots) |*slot| slot.* = create(1);
    for (&state.slots) |slot| allocator.destroy(slot);
    for (&state.slots) |slot| allocator.destroy(slot);
    return 0;
}
