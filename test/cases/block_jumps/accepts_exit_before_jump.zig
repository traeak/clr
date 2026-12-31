const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    blk: {
        if (condition()) {
            x = 1;
            if (condition()) std.process.exit(1);
            break :blk;
        }
        x = 2;
    }
    return x;
}
