fn valueOf(pointer: ?*u8) !*u8 {
    const value = pointer orelse return error.Missing;
    return value;
}

// `valueOf` always fails, which isn't an error in the program.
fn increment(pointer: ?*u8) !void {
    const value = try valueOf(pointer);
    value.* = 1;
}

pub fn main() u8 {
    var pointer: ?*u8 = null;
    _ = &pointer;
    increment(pointer) catch return 0;
    return 1;
}
