const std = @import("std");

var number: u32 = undefined;
var other: u32 = undefined;

fn setNumber(fail: bool) !void {
    if (fail) return error.Failed;
    number = 1;
}

fn getOther(fail: bool) !u32 {
    if (fail) return error.Failed;
    other = 1;
    return other;
}

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    try setNumber(args.skip());
    if (number == 3) return error.Unexpected; // setNumber only returns if it set the number
    _ = try getOther(args.skip());
    if (other == 3) return error.Unexpected;
}
