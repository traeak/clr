fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
fn fill(t: *[16]u8) void {
    for (t) |*w| {
        w.* = 1;
        if (condition()) return;
    }
}
pub fn main() u8 {
    var x: [16]u8 = undefined;
    fill(&x);
    return x[12];
}
