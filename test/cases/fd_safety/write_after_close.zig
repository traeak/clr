const std = @import("std");

pub fn main() !void {
    const fd = try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_write_after_close", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    _ = std.os.linux.close(fd);
    const buf = "hello";
    _ = std.os.linux.write(fd, buf, buf.len); // ERROR: use-after-close
}
