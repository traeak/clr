fn take(data: []const u8, n: usize, pad: []u8) []const u8 {
    if (n <= data.len) return data[0..n];
    @memset(pad[0..n], 0);
    return pad[0..n];
}

export fn load(data: [*]const u8, len: usize, rows: usize) u8 {
    var pad: [16]u8 = undefined;
    var sum: u8 = 0;
    var row = rows;
    while (row > 0) : (row -= 1) sum ^= take(data[0..len], 16, &pad)[3];
    return sum;
}
