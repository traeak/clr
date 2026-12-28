const std = @import("std");

pub fn main() !void {
    const fd: i32 = @intCast(std.os.linux.epoll_create1(0));
    _ = std.os.linux.close(fd);
    _ = std.os.linux.close(fd); // ERROR: double-close
}
