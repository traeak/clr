// Constant slices inside other constants can be read wherever the constant is passed, returned or selected.
const Named = struct { name: []const u8, number: u8 };

fn nested(slices: []const []const u8) u8 {
    return slices[0][0];
}

fn optional(maybe: ?[]const u8) u8 {
    const slice = maybe orelse return 0;
    return slice[0];
}

fn field(named: Named) u8 {
    return named.name[0];
}

fn returned(condition: bool) ?[]const u8 {
    if (condition) return "ab";
    return null;
}

fn selected(condition: bool) u8 {
    const slice: []const u8 = if (condition) "ab" else "cd";
    return slice[0];
}

pub fn main() u8 {
    var condition = true;
    _ = &condition;

    const slice = returned(condition) orelse return 1;
    if (slice[0] != 'a') return 1;
    if (nested(&.{ "ab", "cd" }) != 'a') return 1;
    if (optional("ab") != 'a') return 1;
    if (field(.{ .name = "ab", .number = 1 }) != 'a') return 1;
    if (selected(condition) != 'a') return 1;
    return 0;
}
