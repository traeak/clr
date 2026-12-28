const std = @import("std");

pub fn main(init: std.process.Init) u8 {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next() orelse return 1;

    var maybe_file: ?std.Io.File = std.Io.Dir.cwd().openFile(init.io, path, .{}) catch return 1;
    const file = maybe_file.?;
    file.close(init.io);
    maybe_file = null;
    return 0;
}
