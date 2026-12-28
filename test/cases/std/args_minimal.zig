const std = @import("std");

pub fn main(init: std.process.Init.Minimal) u8 {
    var args = init.args.iterate();
    _ = args.skip();
    const path = args.next() orelse return 0;
    return if (path.len > 0) 0 else 1;
}
