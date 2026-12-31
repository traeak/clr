fn setMany(value: *u8) void {
    for (0..16) |_| value.* = 1;
}

pub fn main() u8 {
    var x: [16]u8 = undefined;
    setMany(&x[0]);
    return x[3];
}
