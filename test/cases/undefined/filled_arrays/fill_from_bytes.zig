const std = @import("std");

fn sum(in: *const [64]u8) u32 {
    var x: [16]u32 = undefined;
    for (&x, 0..) |*w, i| w.* = std.mem.readInt(u32, in[i * 4 ..][0..4], .little);
    return x[3];
}

pub fn main() u8 {
    var in: [64]u8 = @splat(1);
    _ = &in;
    return if (sum(&in) == 0x01010101) 0 else 1;
}
