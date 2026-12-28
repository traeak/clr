const std = @import("std");

var by_if: u32 = undefined;
var by_switch: u32 = undefined;

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    var n: u8 = 0;
    if (args.skip()) {
        by_if = 1;
        n = 1;
    } else {
        by_if = 2;
    }
    switch (n) {
        0 => by_switch = 1,
        else => by_switch = 2,
    }
    if (by_if == 3 or by_switch == 3) return error.Unexpected;
}
