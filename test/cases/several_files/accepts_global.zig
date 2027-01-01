const counter = @import("counter.zig");

pub fn main() u8 {
    counter.add(2);
    counter.total += 1;
    return @truncate(counter.total);
}
