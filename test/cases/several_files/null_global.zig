const counter = @import("counter.zig");

pub fn main() u8 {
    const item = counter.item;
    return @truncate(item.?.*);
}
