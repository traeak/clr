const std = @import("std");

pub fn main() !void {
    const fd: i32 = @intCast(std.os.linux.epoll_create1(0));
    _ = fd;
    // ERROR: epoll fd leaked
}
