const std = @import("std");

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_valid", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    _ = std.os.linux.close(fd);
    // OK: properly opened and closed
}
