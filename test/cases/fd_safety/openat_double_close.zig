const std = @import("std");

pub fn main() !void {
    const dir_fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp", .{ .ACCMODE = .RDONLY }, 0);
    const fd = try std.posix.openat(dir_fd, "clr_test_openat", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(fd); // ERROR: double-close
    _ = std.os.linux.close(dir_fd);
}
