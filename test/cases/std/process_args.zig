const std = @import("std");

pub fn main(init: std.process.Init) u8 {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    _ = args.next();
    return 0;
}
