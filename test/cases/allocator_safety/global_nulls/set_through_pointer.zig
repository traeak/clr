const Cache = struct { item: ?*u8 = null, size: ?u16 = 4, count: u8 = 0 };
var cache: Cache = .{};
var value: u8 = 1;

pub fn main() u8 {
    const p = &cache;
    p.item = &value;
    return cache.item.?.*;
}
