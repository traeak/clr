const std = @import("std");

// f() always returns null, so the body never runs.
fn f() ?*u8 {
    return null;
}

pub fn main() u8 {
    if (f()) |p| std.heap.page_allocator.destroy(p);
    return 0;
}
