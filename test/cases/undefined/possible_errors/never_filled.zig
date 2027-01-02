export fn load(n: usize) u8 {
    var buffer: [16]u8 = undefined;
    _ = &buffer;
    var sum: usize = 0;
    for (0..n) |i| sum += i;
    return buffer[sum % 16];
}
