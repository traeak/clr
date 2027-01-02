fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    var n: usize = 0;
    var i: u8 = 0;
    while (i < 7) : (i += 1) switch (i) {
        1, 3 => { buffer[n] = i; n += 1; },
        else => {},
    };
    return buffer[0];
}
