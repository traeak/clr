const names: []const []const u8 = &.{ "a", "bc", "def" };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var sum: usize = names[runtime(1)].len;
    for (names) |name| sum += name.len;
    return @intCast(sum);
}
