const std = @import("std");

pub fn main() !void {
    // All operations use defined fds - no errors expected
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_valid", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    const data = "hello";
    _ = std.os.linux.write(fd, data, data.len);
    var buf: [10]u8 = undefined;
    _ = std.posix.read(fd, &buf) catch 0;
    _ = std.os.linux.close(fd);
}
