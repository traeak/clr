fn take(data: []const u8, n: usize, pad: []u8) []const u8 {
    if (n <= data.len) return data[0..n];
    @memset(pad[0..n], 0);
    return pad[0..n];
}

export fn load(data: [*]const u8, len: usize) u8 {
    var pad: [16]u8 = undefined;
    var other: [16]u8 = undefined;
    const taken = take(data[0..len], 16, &pad);
    if (len == 3) @memcpy(&pad, &other);
    other[0] = 1;
    return taken[3];
}
