const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const Inner = struct { at: ?**u8 = null };
const Outer = struct { id: u8 = 0, inner: [2]Inner = @splat(.{}) };
var slot: *u8 = undefined;
var outer: Outer = .{ .inner = .{ .{}, .{ .at = &slot } } };

pub fn main() u8 {
    slot = create(1);
    allocator.destroy(slot);
    if (outer.inner[1].at) |at| allocator.destroy(at.*);
    return 0;
}
