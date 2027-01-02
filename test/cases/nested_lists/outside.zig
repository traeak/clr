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
    var other: List = .empty;
    other.append(gpa, 1) catch @panic("out of memory");
    for (all.items) |_| gpa.free(other.allocatedSlice());
    all.deinit(gpa);
    return 0;
}
