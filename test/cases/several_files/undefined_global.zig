const counter = @import("counter.zig");

pub fn main() u8 {
    return @truncate(counter.unset);
}
