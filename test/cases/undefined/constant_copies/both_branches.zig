export fn copy(number: u32) u8 {
    var buffer: [8]u8 = undefined;
    if (number == 4) {
        @memcpy(buffer[0..4], "four");
    } else {
        @memcpy(buffer[0..4], "none");
    }
    return buffer[2];
}
