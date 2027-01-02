const std = @import("std");
const gpa = std.heap.page_allocator;
const List = std.ArrayList(u8);

fn fill(all: *std.ArrayList(List), count: usize) void {
    for (0..count) |_| {
        var list: List = .empty;
        list.append(gpa, 1) catch @panic("out of memory");
        all.append(gpa, list) catch @panic("out of memory");
    }
}

pub fn main() u8 {
    var count: usize = 3;
    _ = &count;
    var all: std.ArrayList(List) = .empty;
    fill(&all, count);
    for (all.items) |one| gpa.free(one.allocatedSlice());
    for (all.items) |one| gpa.free(one.allocatedSlice());
    all.deinit(gpa);
    return 0;
}
