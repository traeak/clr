const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    const y: u8 = blk: {
        if (condition()) break :blk 1;
        x = 1;
        break :blk 2;
    };
    return x + y;
}
