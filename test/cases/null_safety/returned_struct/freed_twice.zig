const std = @import("std");
const Word = struct { text: []u8, start: usize, end: usize };

fn create(allocator: std.mem.Allocator, len: usize) ?Word {
    const text = allocator.alloc(u8, len) catch return null;
    return .{ .text = text, .start = 0, .end = len };
}

pub fn main() u8 {
    const allocator = std.heap.c_allocator;
    const word = create(allocator, 4) orelse return 0;
    allocator.free(word.text);
    allocator.free(word.text);
    return 0;
}
