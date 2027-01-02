fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}

fn fill(buffer: *[16]u8, n: usize) void {
    if (condition()) return;
    var i: usize = 0;
    while (i < n) : (i += 2) buffer[i] = 1;
}

pub fn main() u8 {
    var buffer: [16]u8 = undefined;
    fill(&buffer, 7);
    return buffer[3];
}
