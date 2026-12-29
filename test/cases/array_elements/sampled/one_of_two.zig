const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn length() usize {
    var n: usize = 30;
    _ = &n;
    return n;
}

fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    const n: usize = if (condition()) 3 else length();
    const long = allocator.alloc(*u8, n) catch std.process.exit(1);
    for (long) |*item| item.* = create(1);
    const short = allocator.alloc(*u8, 3) catch std.process.exit(1);
    for (short) |*item| item.* = create(2);
    const either = if (condition()) long else short;
    for (either) |item| allocator.destroy(item);
    allocator.free(long);
    allocator.free(short);
    return 0;
}
