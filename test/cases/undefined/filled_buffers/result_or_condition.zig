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
    if (!read(&head) and condition()) return 0;
    return head[3];
}
