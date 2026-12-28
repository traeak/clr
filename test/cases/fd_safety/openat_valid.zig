const std = @import("std");

pub fn main() !void {
    const dir_fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp", .{ .ACCMODE = .RDONLY }, 0);
    const fd = try std.posix.openat(dir_fd, "clr_test_openat_valid", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(dir_fd);
    // OK: both fds properly closed
}
