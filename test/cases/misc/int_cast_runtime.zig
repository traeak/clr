const std = @import("std");

fn narrow(value: usize) u8 {
    return @intCast(value);
}

fn limit(value: usize) ?usize {
    if (value > 100) return null;
    const small: u32 = @intCast(value);
    return small;
}

pub fn main() u8 {
    var value: usize = 5;
    _ = &value;
    const wide = limit(value) orelse return 1;
    return narrow(wide) - 5;
}
