const std = @import("std");

pub fn main() !void {
    const fd: i32 = @intCast(std.os.linux.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0));
    _ = std.os.linux.close(fd);
    var buf: [1]u8 = undefined;
    _ = std.posix.read(fd, &buf) catch 0; // ERROR: use-after-close
}
