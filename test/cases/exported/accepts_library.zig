const std = @import("std");
/// Uses functions of the standard library that unwrap optionals of their own.
export fn find(text: [*:0]const u8, c: u8) isize {
    const all = std.mem.span(text);
    return if (std.mem.indexOfScalar(u8, all, c)) |index| @intCast(index) else -1;
}
export fn sameText(a: [*:0]const u8, b: [*:0]const u8) bool {
    return std.mem.eql(u8, std.mem.span(a), std.mem.span(b));
}
