const names = [_]?[]const u8{ "a", null, "def" };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    if (names[runtime(1)]) |name| return name[0];
    return 0;
}
