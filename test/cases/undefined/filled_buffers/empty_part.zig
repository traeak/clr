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
    var len: usize = 0;
    _ = &len;
    var file: File = .{ .left = 100 };
    var head: [30]u8 = undefined;
    if (!file.read(head[0..len])) return 0;
    return head[3];
}
