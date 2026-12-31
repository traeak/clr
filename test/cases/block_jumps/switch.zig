const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    var n: u8 = 2;
    _ = &n;
    blk: {
        switch (n) {
            0 => break :blk,
            1 => x = 3,
            else => x = 4,
        }
        x += 1;
    }
    return x;
}
