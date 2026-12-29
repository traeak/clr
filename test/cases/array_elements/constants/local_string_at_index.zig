fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var names = [_][]const u8{ "a", "bc", "def" };
    _ = &names;
    return @intCast(names[runtime(1)].len);
}
