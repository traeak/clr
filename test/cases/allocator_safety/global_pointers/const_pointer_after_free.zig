const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Holder = struct { item: *u8 = undefined, id: u8 = 0 };
var holder: Holder = .{};
var cursor: *const Holder = &holder;

fn free(target: *const Holder) void {
    allocator.destroy(target.item);
}

pub fn main() u8 {
    holder.item = create(1);
    free(&holder);
    return cursor.item.*;
}
