fn fill(kind: u8) u8 {
    var x: [64]u8 = undefined;
    for (&x, 0..) |*w, i| {
        switch (i % 3) {
            0 => w.* = kind,
            1 => w.* = 1,
            else => {},
        }
    }
    return x[5];
}

pub fn main() u8 {
    var kind: u8 = 1;
    _ = &kind;
    return fill(kind);
}
