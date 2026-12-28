const std = @import("std");

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_double_close", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(fd); // ERROR: double-close
}
