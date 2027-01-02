const std = @import("std");
const gpa = std.heap.page_allocator;
const S = struct { list: std.ArrayList(u8) };
fn make(s: *S) void {
    var list: std.ArrayList(u8) = .empty;
    list.append(gpa, 1) catch {};
    s.* = .{ .list = list };
}
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var s: S = undefined;
    make(&s);
    s.list.deinit(gpa);
    return 0;
}
