const std = @import("std");

fn f() ?*u8 {
    return null;
}

pub fn main() u8 {
    const p = f() orelse unreachable;
    p.* = 1;
    return 0;
}
