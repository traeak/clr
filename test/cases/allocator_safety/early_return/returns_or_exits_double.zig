const std = @import("std");
const allocator = std.heap.page_allocator;

const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn create(value: u8) *u8 {
    const pointer = allocator.create(u8) catch std.process.exit(1);
    pointer.* = value;
    return pointer;
}

fn print(quiet: *bool) void {
    if (quiet.*) return;
    const extra = create(2);
    extra.* = 3;
    std.process.exit(1);
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const pointer = create(1);
    var quiet = true;
    print(&quiet);
    allocator.destroy(pointer);
    allocator.destroy(pointer);
    return 0;
}
