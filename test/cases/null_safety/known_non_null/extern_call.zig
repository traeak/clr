const std = @import("std");
const allocator = std.heap.page_allocator;

extern fn change(optional: *?*u8) void;

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

pub fn main() u8 {
    const pointer = create(1);
    var optional: ?*u8 = pointer;
    change(&optional);
    if (optional) |value| allocator.destroy(value);
    return 0;
}
