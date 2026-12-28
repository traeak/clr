const std = @import("std");

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_dup_leak", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    const fd2: i32 = @intCast(std.os.linux.dup(fd));
    _ = std.os.linux.close(fd);
    _ = fd2;
    // ERROR: fd2 leaked (dup'd fd not closed)
}
