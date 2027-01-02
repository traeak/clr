export fn count(data: *const [16]u8) u32 {
    var found: [16]u8 = undefined;
    var n: usize = 0;
    for (data) |byte| {
        if (byte == 0) continue;
        found[n] = byte;
        n += 1;
    }
    var large: u32 = 0;
    var sum: u32 = 0;
    for (found[0..n]) |byte| {
        if (byte > 9) large += 1;
        sum += byte;
    }
    return sum + large;
}
