fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    var j: usize = 0;
    while (j < 3) : (j += 1) {
        @memset(&buffer, 1);
        var i: usize = 0;
        while (i < 7) : (i += 1) {
            if (condition()) buffer = undefined;
        }
        if (buffer[2] == 9) return 1;
    }
    return 0;
}
