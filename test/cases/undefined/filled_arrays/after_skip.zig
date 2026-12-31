fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
pub fn main() u8 {
    var x: [16]u8 = undefined;
    blk: {
        if (condition()) break :blk;
        for (&x) |*w| w.* = 1;
    }
    return x[3];
}
