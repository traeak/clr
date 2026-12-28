const std = @import("std");

var global: u32 = undefined;

fn set(n: u8) void {
    switch (n) {
        0 => return,
        else => {
            global = 1;
            return;
        },
    }
}

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    set(if (args.skip()) 1 else 0);
    if (global == 3) return error.Unexpected; // ERROR: undefined if n was 0
}
