const std = @import("std");
const allocator = std.heap.page_allocator;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

const S = struct { items: []*u8 };
fn cut(s: *S) void { s.items = s.items[0..1]; }
pub fn main() u8 {
    var array = [_]*u8{ create(1), create(2), create(3) };
    var s: S = .{ .items = &array };
    cut(&s);
    for (s.items) |item| allocator.destroy(item);
    return 0;
}
