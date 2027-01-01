const std = @import("std");
export fn quit(code: u8) noreturn {
    std.process.exit(code);
}
