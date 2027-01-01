const std = @import("std");
export fn length(text: [*:0]const u8) usize {
    return std.mem.span(text).len;
}
