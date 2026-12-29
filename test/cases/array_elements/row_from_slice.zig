const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn readRow(rows: []const [2]*u8, i: usize) u8 {
    var row = rows[i];
    _ = &row;
    return row[0].*;
}

pub fn main() u8 {
    const pointer = create(1);
    const rows = [_][2]*u8{ .{ pointer, pointer }, .{ pointer, pointer } };
    const value = readRow(&rows, 1);
    allocator.destroy(pointer);
    return value;
}
