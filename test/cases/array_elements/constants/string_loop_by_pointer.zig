const names = [_][]const u8{ "a", "bc", "def" };

pub fn main() u8 {
    var sum: usize = 0;
    for (&names) |*name| sum += name.len;
    return @intCast(sum);
}
