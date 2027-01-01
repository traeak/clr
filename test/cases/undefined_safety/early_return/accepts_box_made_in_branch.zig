const std = @import("std");
const Box = struct { id: u8, value: *u8 };

fn condition() bool {
    var x: bool = true;
    _ = &x;
    return x;
}

/// Both paths make a box, and each has its own value.
fn makeBox(allocator: std.mem.Allocator, small: bool) *Box {
    if (small) {
        const value = allocator.create(u8) catch unreachable;
        value.* = 1;
        const box = allocator.create(Box) catch unreachable;
        box.* = .{ .id = 1, .value = value };
        return box;
    }
    const box = allocator.create(Box) catch unreachable;
    const value = allocator.create(u8) catch unreachable;
    value.* = 2;
    box.* = .{ .id = 2, .value = value };
    return box;
}

pub fn main() u8 {
    const allocator = std.heap.c_allocator;
    const box = makeBox(allocator, condition());
    const result = box.value.* + box.id;
    allocator.destroy(box.value);
    allocator.destroy(box);
    return result;
}
