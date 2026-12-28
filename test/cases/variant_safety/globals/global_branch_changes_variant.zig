const std = @import("std");

const Value = union(enum) { int: i32, float: f32 };

var global: Value = .{ .float = 3.14 };

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    if (args.skip()) global = .{ .int = 1 };
    const float = global.float; // ERROR: an int on one path
    _ = float;
}
