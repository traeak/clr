const std = @import("std");

fn next() ?[]const u8 {
    return null;
}

// The code after each orelse never runs, but it is still analyzed and needs a value.
pub fn main() u8 {
    var sum: u8 = 0;
    var i: u8 = 0;
    while (i < 3) : (i += 1) {
        const s = next() orelse continue;
        for (s) |c| sum +%= c;
    }
    found: {
        const s = next() orelse break :found;
        sum +%= s[0];
    }
    var c = true;
    _ = &c;
    const s = next() orelse {
        if (c) return 0 else return 1;
    };
    return sum +% s[0];
}
