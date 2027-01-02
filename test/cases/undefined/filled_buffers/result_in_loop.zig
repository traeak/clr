fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

fn read(buffer: *[16]u8) bool {
    if (condition()) return false;
    @memset(buffer, 1);
    return true;
}

pub fn main() u8 {
    var head: [16]u8 = undefined;
    var other: [16]u8 = undefined;
    var i: u8 = 0;
    while (i < 2) : (i += 1) {
        if (!read(&head)) return 0;
        if (!condition()) _ = read(&other);
    }
    return other[3];
}
