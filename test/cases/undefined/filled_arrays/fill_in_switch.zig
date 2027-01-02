fn next(kind: u8) error{End}!u8 {
    if (kind == 7) return error.End;
    return kind;
}

fn read(kind: u8) error{End}!u8 {
    switch (kind) {
        1 => {
            var x: [64]u8 = undefined;
            for (&x) |*w| w.* = try next(kind);
            return x[5];
        },
        2 => return error.End,
        else => return 0,
    }
}

pub fn main() u8 {
    var kind: u8 = 1;
    _ = &kind;
    return read(kind) catch 0;
}
