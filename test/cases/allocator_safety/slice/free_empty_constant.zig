const std = @import("std");

const Holder = struct { list: std.ArrayList(u8) };

var global: []u8 = &.{};

fn emptySlice() ![]u8 {
    return &.{};
}

pub fn main() !void {
    const allocator = std.heap.page_allocator;

    var local: []u8 = &.{};
    _ = &local;
    allocator.free(local);
    allocator.free(local); // freeing nothing twice is fine too

    allocator.free(global);
    allocator.free(try emptySlice());

    var holder: Holder = .{ .list = .empty };
    _ = &holder;
    allocator.free(holder.list.items);
}
