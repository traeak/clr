const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    blk: {
        for (0..3) |_| {
            if (condition()) break :blk;
        }
        x = 1;
    }
    return x;
}
