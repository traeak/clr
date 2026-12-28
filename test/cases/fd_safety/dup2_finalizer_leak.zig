const std = @import("std");

fn duplicateToTarget(src: std.posix.fd_t, dst: std.posix.fd_t) !void {
    _ = std.os.linux.dup2(src, dst);
}

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_dup2_finalizer_leak", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    defer _ = std.os.linux.close(fd);

    try duplicateToTarget(fd, 100);
}
