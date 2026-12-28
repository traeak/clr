const std = @import("std");

pub fn main() !u8 {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/dev/zero", .{ .ACCMODE = .RDONLY }, 0);
    defer _ = std.os.linux.close(fd);
    var buf: [4]u8 = undefined;
    const n = try std.posix.read(fd, &buf);
    if (n < 1) return 1;
    return buf[0];
}
