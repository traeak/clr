fn value(number: usize) error{End}!u8 {
    if (number > 5) return error.End;
    return 1;
}
inline fn fill(x: *[16]u8) error{End}!void {
    for (x, 0..) |*w, i| w.* = try value(i);
}
pub fn main() u8 {
    var x: [16]u8 = undefined;
    fill(&x) catch {};
    return x[12];
}
