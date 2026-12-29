const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const row = [2]*u8{ create(1), create(2) };
    var rows: [17][2]*u8 = undefined;
    var i: usize = 3;
    _ = &i;
    rows[i] = row;
    const value = rows[i][0].*;
    allocator.destroy(row[0]);
    allocator.destroy(row[1]);
    return value;
}
