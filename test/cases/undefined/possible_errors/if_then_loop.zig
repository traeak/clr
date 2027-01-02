fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    if (condition()) @memset(&buffer, 1);
    var i: usize = 0;
    while (i < 7) : (i += 2) buffer[i] = 1;
    return buffer[2];
}
