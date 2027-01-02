fn read(kind: u8) u8 {
    var x: [16]u8 = undefined;
    switch (kind) {
        1 => for (0..8) |i| {
            x[i] = kind;
        },
        else => return 0,
    }
    return x[12];
}

pub fn main() u8 {
    var kind: u8 = 1;
    _ = &kind;
    return read(kind);
}
