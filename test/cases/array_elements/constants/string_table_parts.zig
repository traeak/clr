const names = [_][]const u8{ "a", "bc", "def" };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var sum: usize = 0;
    for (names[runtime(1)..]) |name| sum += name.len;
    for (names[0..runtime(1)]) |name| sum += name.len;
    return @intCast(sum);
}
