const rows = [_][2][]const u8{ .{ "a", "b" }, .{ "c", "d" } };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var sum: usize = rows[runtime(1)][runtime(0)].len;
    for (rows) |row| {
        for (row) |name| sum += name.len;
    }
    return @intCast(sum);
}
