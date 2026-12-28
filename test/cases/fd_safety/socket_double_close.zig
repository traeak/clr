const std = @import("std");

pub fn main() !void {
    const fd: i32 = @intCast(std.os.linux.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0));
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(fd); // ERROR: double-close
}
