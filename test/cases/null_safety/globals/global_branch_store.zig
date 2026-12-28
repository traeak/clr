const std = @import("std");

var global: ?u32 = null;

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    if (args.skip()) {
        global = 1;
    } else {
        global = 2;
    }
    if (global.? == 3) return error.Unexpected;
}
