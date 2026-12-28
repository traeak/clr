const std = @import("std");

// Every branch replaces the variant, so the first one is gone.
const Value = union(enum) { int: i32, float: f32 };

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    var value: Value = .{ .float = 3.14 };
    if (args.skip()) {
        value = .{ .int = 1 };
    } else {
        value = .{ .int = 2 };
    }
    const int = value.int;
    _ = int;
}
