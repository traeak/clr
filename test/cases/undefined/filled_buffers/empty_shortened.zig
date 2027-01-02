const File = struct {
    left: usize,

    fn read(file: *File, buffer: []u8) bool {
        if (buffer.len == 0) return true;
        if (file.left < buffer.len) return false;
        file.left -= buffer.len;
        for (buffer) |*b| b.* = 1;
        @memset(buffer, 2);
        return true;
    }
};

pub fn main() u8 {
    const allocator = @import("std").heap.page_allocator;
    var len: usize = 20;
    _ = &len;
    var file: File = .{ .left = 100 };
    const buffer = allocator.alloc(u8, len) catch return 0;
    defer allocator.free(buffer);
    var part = buffer;
    part.len = len - 20;
    if (!file.read(part)) return 0;
    return buffer[3];
}
