const std = @import("std");

pub fn main() !void {
    const fd: i32 = @intCast(std.os.linux.socket(std.posix.AF.INET, std.posix.SOCK.STREAM, 0));
    _ = fd;
    // ERROR: fd leaked
}
