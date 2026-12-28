const std = @import("std");

pub fn main(init: std.process.Init) u8 {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next() orelse return 1;

    const file = std.Io.Dir.cwd().openFile(init.io, path, .{}) catch return 1;
    const stat_result = file.stat(init.io);
    file.close(init.io);

    _ = stat_result catch return 1;
    return 0;
}
