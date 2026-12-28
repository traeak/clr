const std = @import("std");

fn openFile() !std.posix.fd_t {
    return try std.posix.openat(std.posix.AT.FDCWD, "/tmp/clr_test_return", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644);
    // OK: fd is returned, ownership transferred to caller
}

pub fn main() !void {
    const fd = try openFile();
    _ = std.os.linux.close(fd);
    // OK: caller properly closes the returned fd
}
