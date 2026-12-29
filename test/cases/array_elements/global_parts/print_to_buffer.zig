const std = @import("std");
var buffer: [64]u8 = undefined;

pub fn main() u8 {
    const text = std.fmt.bufPrint(&buffer, "{d}", .{5}) catch return 1;
    return text[0];
}
