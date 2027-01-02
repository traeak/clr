const std = @import("std");

pub fn main() u8 {
    var factor: i32 = 3;
    _ = &factor;
    const basic: [16]u8 = @splat(7);
    var x: [16]u8 = undefined;
    for (&basic, &x) |b, *w| {
        w.* = @intCast(std.math.clamp(@divTrunc(@as(i32, b) * factor, 2), 1, 255));
    }
    return x[3];
}
