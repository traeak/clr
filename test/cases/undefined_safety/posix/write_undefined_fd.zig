const std = @import("std");

pub fn main() !void {
    var fd: std.posix.fd_t = undefined;
    _ = &fd; // prevent "never mutated" warning
    const data = "hello";
    _ = std.os.linux.write(fd, data, data.len); // ERROR: writing to undefined fd
}
