fn read(kind: u8) u8 {
    var x: [16]u8 = undefined;
    switch (kind) {
        1 => for (&x) |*w| {
            w.* = 1;
        },
        else => {},
    }
    return x[5];
}

pub fn main() u8 {
    var kind: u8 = 2;
    _ = &kind;
    return read(kind);
}
