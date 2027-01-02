export fn copy(number: u32) u8 {
    var buffer: [8]u8 = undefined;
    _ = &buffer;
    if (number == 4) @memcpy(&buffer, "fourfour");
    return buffer[2];
}
