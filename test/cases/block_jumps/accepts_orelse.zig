const std = @import("std");
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn get() ?u8 {
    return if (condition()) 3 else null;
}
pub fn main() u8 {
    var x: u8 = 0;
    for (0..3) |_| {
        const v = get() orelse continue;
        x = v;
    }
    return x;
}
