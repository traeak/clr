const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: u8 = undefined;
    outer: {
        inner: {
            if (condition()) break :outer;
            if (condition()) break :inner;
        }
        x = 1;
    }
    return x;
}
