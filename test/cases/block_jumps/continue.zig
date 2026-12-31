const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    for (0..3) |_| {
        if (condition()) continue;
        x = 1;
    }
    return x;
}
