fn setFirst(x: *[16]u8) void {
    x[0] = 1;
}

pub fn main() u8 {
    var x: [16]u8 = undefined;
    for (0..16) |_| setFirst(&x);
    return x[3];
}
