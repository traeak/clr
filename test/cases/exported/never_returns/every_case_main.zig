const std = @import("std");

fn fail(e: error{ First, Second }) noreturn {
    switch (e) {
        error.First => std.process.exit(1),
        error.Second => std.process.exit(2),
    }
}

fn check(number: u32) error{ First, Second }!void {
    if (number == 7) return error.First;
    if (number == 9) return error.Second;
}

pub fn main() void {
    var number: u32 = 5;
    _ = &number;
    check(number) catch |e| fail(e);
}
