const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    const y: u8 = blk: {
        if (condition()) break :blk 1;
        break :blk 2;
    };
    return y;
}
