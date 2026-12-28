const std = @import("std");

// Every branch replaces the variant, so the first one is gone.
const Value = union(enum) { int: i32, float: f32 };

var global: Value = .{ .float = 3.14 };

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    if (args.skip()) {
        global = .{ .int = 1 };
    } else {
        global = .{ .int = 2 };
    }
    const int = global.int;
    _ = int;
}
