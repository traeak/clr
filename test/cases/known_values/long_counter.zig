const std = @import("std");

const Counter = struct {
    buffer: *u8,
    index: u32 = 0,

    fn next(self: *Counter) ?u32 {
        if (self.index >= 5000) return null;
        self.index += 1;
        return self.index;
    }
};

// Far more runs than CLR follows one by one
pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const buffer = allocator.create(u8) catch return 1;
    var counter = Counter{ .buffer = buffer };
    while (counter.next()) |value| buffer.* = @truncate(value);
    allocator.destroy(buffer);
    return 0;
}
