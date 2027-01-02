fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    @memset(&buffer, 0);
    var i: usize = 0;
    while (i < 7) : (i += 1) {
        if (condition()) buffer = undefined;
    }
    return buffer[2];
}
