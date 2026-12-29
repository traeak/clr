const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    const first = create(1);
    const second = create(2);
    var items = [_]*u8{ first, second };
    var i: usize = 1;
    _ = &i;
    if (condition()) items[i] = first;
    const value = items[0].* +% items[1].*;
    allocator.destroy(first);
    allocator.destroy(second);
    return value;
}
