const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const file = try std.Io.Dir.cwd().openFile(init.io, "/tmp/clr_test_io_file", .{});
    file.close(init.io);
    file.close(init.io); // ERROR: double-close
}
