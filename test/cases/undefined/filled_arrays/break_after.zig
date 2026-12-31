fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (&x) |*w| {
        w.* = 1;
        if (condition()) break;
    }
    return x[12];
}
