// The only way out of the function is the return inside the loop, which frees.
const std = @import("std");

fn poll(count: usize) bool {
    return count > 2;
}

fn work(allocator: std.mem.Allocator) u8 {
    const ptr = allocator.create(u8) catch return 1;
    ptr.* = 1;
    var count: usize = 0;
    while (true) {
        count += 1;
        if (poll(count)) {
            allocator.destroy(ptr);
            return 0;
        }
    }
}

pub fn main() u8 {
    return work(std.heap.page_allocator);
}
