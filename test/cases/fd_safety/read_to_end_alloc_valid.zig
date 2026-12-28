const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.page_allocator;
    var args = init.minimal.args.iterate();
    _ = args.next();
    const path_arg = args.next() orelse return;

    const file = try std.Io.Dir.cwd().openFile(init.io, path_arg, .{});
    defer file.close(init.io);

    var reader = file.reader(init.io, &.{});
    const contents = try reader.interface.allocRemaining(allocator, .limited(1024));
    defer allocator.free(contents);
}
