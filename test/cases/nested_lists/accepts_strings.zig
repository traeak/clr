const std = @import("std");
const gpa = std.heap.page_allocator;

fn fill(all: *std.ArrayList([]u8), count: usize) void {
    for (0..count) |_| {
        const one = gpa.alloc(u8, 4) catch @panic("out of memory");
        all.append(gpa, one) catch @panic("out of memory");
    }
}

pub fn main() u8 {
    var count: usize = 3;
    _ = &count;
    var all: std.ArrayList([]u8) = .empty;
    fill(&all, count);
    for (all.items) |one| gpa.free(one);
    all.deinit(gpa);
    return 0;
}
