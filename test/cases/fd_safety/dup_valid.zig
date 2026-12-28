const std = @import("std");

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_dup_valid", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    const fd2: i32 = @intCast(std.os.linux.dup(fd));
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(fd2);
    // OK: both fds properly closed
}
