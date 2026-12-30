const Item = struct { run: ?*const fn () void = null, size: ?u8 = 1 };
var hooks: [4]?*const fn () void = @splat(null);
var results: [3]anyerror!?*u8 = @splat(null);
var items: [4]?Item = .{ null, .{}, null, null };

pub fn main() u8 {
    for (hooks) |hook| {
        if (hook) |run| run();
    }
    const result = results[1] catch return 1;
    if (result) |pointer| return pointer.*;
    if (items[1]) |item| return item.size orelse 0;
    return 0;
}
