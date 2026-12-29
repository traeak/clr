const std = @import("std");

pub fn main(init: std.process.Init) !u8 {
    const file = try std.Io.Dir.cwd().openFile(init.io, "/dev/zero", .{});
    defer file.close(init.io);
    var first: [4]u8 = undefined;
    var second: [4]u8 = undefined;
    const count = try file.readStreaming(init.io, &.{ &first, &second });
    if (count < 8) return 1;
    return first[0] +% second[0];
}
