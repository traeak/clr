const Entry = struct { name: []const u8, id: u8 };
const entries = [_]Entry{ .{ .name = "a", .id = 1 }, .{ .name = "bc", .id = 2 } };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    var sum: usize = entries[runtime(1)].name.len;
    for (entries) |entry| sum += entry.id;
    for (&entries) |*entry| sum += entry.name.len;
    return @intCast(sum);
}
