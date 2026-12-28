const std = @import("std");

// The code after each orelse never runs, but leaving the function is not an error.
fn f() ?*u8 {
    return null;
}

fn exits() void {
    const p = f() orelse std.process.exit(0);
    p.* = 1;
}

pub fn main() u8 {
    var c = true;
    _ = &c;
    if (c) exits();
    const p = f() orelse return 0;
    p.* = 1;
    return 0;
}
