const Pair = struct { first: ?u8 = null, second: ?u8 = null };

pub fn main() u8 {
    var pair: Pair = .{};
    _ = &pair;
    return pair.second.?;
}
