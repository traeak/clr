fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var result: u8 = 0;
    var i: u8 = 0;
    while (i < 5) : (i += 1) {
        var buffer: [16]u8 = undefined;
        if (condition()) @memset(&buffer, i);
        result = buffer[3];
    }
    return result;
}
