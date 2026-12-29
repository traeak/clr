const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Holder = struct {
    item: ?*u8 = null,
    other: ?*u8 = null,
    value: u8 = 0,
};

fn fill(holder: *Holder) void {
    holder.item = create(1);
}

fn clear(holder: *Holder) void {
    if (holder.item) |item| allocator.destroy(item);
    holder.* = .{};
}

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var holder: Holder = .{};
    if (runtime(1) == 1) holder.item = create(1);
    if (holder.item) |item| allocator.destroy(item);
    return 0;
}
