fn digits(number: u32, buffer: *[16]u8) []const u8 {
    var len: usize = 0;
    var left = number;
    while (left != 0) : (len += 1) {
        buffer[buffer.len - 1 - len] = @intCast(left % 10);
        left /= 10;
    }
    return buffer[buffer.len - len ..];
}

export fn first(number: u32) u8 {
    var buffer: [16]u8 = undefined;
    const all = digits(number, &buffer);
    const digit = all[0];
    var other: u8 = undefined;
    _ = &other;
    return digit + other;
}
