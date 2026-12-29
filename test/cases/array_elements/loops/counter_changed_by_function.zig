const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn skip(i: *usize) void {
    i.* += 1;
}

pub fn main() u8 {
    const items = [_]*u8{ create(1), create(2), create(3) };
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        allocator.destroy(items[i]);
        skip(&i);
    }
    return 0;
}
