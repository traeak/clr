fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: [4][8]u8 = undefined;
    outer: for (&x) |*row| {
        for (row) |*w| {
            w.* = 1;
            if (condition()) break :outer;
        }
    }
    return x[3][3];
}
