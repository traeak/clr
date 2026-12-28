const std = @import("std");

var global: u32 = 0;

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    if (args.skip()) global = undefined;
    if (global == 3) return error.Unexpected; // ERROR: undefined on one path
}
