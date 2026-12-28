const std = @import("std");

pub fn main(init: std.process.Init) !u8 {
    const file = try std.Io.Dir.cwd().openFile(init.io, "/dev/zero", .{});
    defer file.close(init.io);
    var buf: [4]u8 = undefined;
    const n = try file.readStreaming(init.io, &.{&buf});
    if (n < 1) return 1;
    return buf[0];
}
