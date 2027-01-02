const std = @import("std");
const Chunk = struct { data: usize, len: usize, last: bool };

fn chunkAt(file: []const u8, at: usize) ?Chunk {
    if (file.len < at + 2) return null;
    return .{ .data = at + 2, .len = file[at], .last = file[at + 1] == 1 };
}

fn load(gpa: std.mem.Allocator, file: []const u8) error{ Failed, OutOfMemory }!usize {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    var c = chunkAt(file, 0) orelse return error.Failed;
    while (true) {
        if (file.len < c.data + c.len) return error.Failed;
        try list.appendSlice(gpa, file[c.data..][0..c.len]);
        c = chunkAt(file, c.data + c.len) orelse return error.Failed;
        if (c.last) break;
    }
    return list.items.len;
}

export fn run(file: [*]const u8, len: usize) usize {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    return load(arena.allocator(), file[0..len]) catch 0;
}
