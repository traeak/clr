const std = @import("std");
const gpa = std.heap.page_allocator;
const L = struct { items: []u8 = &.{}, cap: usize = 0 };
fn grow(l: *L, size: usize) !void {
    const old = l.items.ptr[0..l.cap];
    if (gpa.remap(old, size)) |new| {
        l.items.ptr = new.ptr;
        l.cap = new.len;
    } else {
        const new = try gpa.alloc(u8, size);
        gpa.free(old);
        l.items.ptr = new.ptr;
        l.cap = new.len;
    }
}
pub fn main() u8 {
    var n: usize = 3;
    _ = &n;
    var l: L = .{};

    grow(&l, 8) catch return 0;
    if (n == 4) grow(&l, 16) catch return 0;
    gpa.free(l.items.ptr[0..l.cap]);
    gpa.free(l.items.ptr[0..l.cap]);
    return 0;
}
