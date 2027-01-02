fn digits(number: u32, buffer: *[16]u8) []const u8 {
    var len: usize = 0;
    var left = number;
    while (left != 0) : (len += 1) {
        buffer[buffer.len - 1 - len] = @intCast(left % 10);
        left /= 10;
    }
    return buffer[buffer.len - len ..];
}

export fn sum(number: u32) u32 {
    var buffer: [16]u8 = undefined;
    var result: u32 = 0;
    for (digits(number, &buffer)) |digit| result += digit;
    return result;
}
