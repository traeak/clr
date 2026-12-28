const std = @import("std");

pub fn main(init: std.process.Init) u8 {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next() orelse return 1;

    var maybe_file: ?std.Io.File = null;
    if (args.next() != null) {
        maybe_file = std.Io.Dir.cwd().openFile(init.io, path, .{}) catch return 1;
    }

    if (maybe_file) |file| {
        file.close(init.io);
    }
    return 0;
}
