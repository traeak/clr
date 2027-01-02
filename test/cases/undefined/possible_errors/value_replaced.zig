export fn first(data: *const [16]u8, n: usize) u8 {
    var found: [16]u8 = undefined;
    var i: usize = 0;
    while (i < n) : (i += 2) found[i & 15] = data[i & 15];
    var value: u8 = undefined;
    if (n > 4) value = found[2];
    return value;
}
