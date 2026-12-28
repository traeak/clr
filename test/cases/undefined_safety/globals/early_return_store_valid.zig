const std = @import("std");

var global: u32 = undefined;

fn set(n: u8) !void {
    switch (n) {
        0 => return error.Failed,
        1 => {
            global = 1;
            return;
        },
        else => {
            global = 2;
            return;
        },
    }
}

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    try set(if (args.skip()) 1 else 0);
    if (global == 3) return error.Unexpected; // set only succeeds if it set the global
}
