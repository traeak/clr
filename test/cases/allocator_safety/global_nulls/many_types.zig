const std = @import("std");
const Mode = enum { on, off };
fn run() void {}
const Types = struct {
    a: ?*const fn () void = null,
    b: ?*const fn () void = &run,
    c: ?std.mem.Allocator = null,
    d: ?std.mem.Allocator = std.heap.page_allocator,
    e: ?Mode = null,
    f: ?Mode = .on,
    g: ?f32 = null,
    h: ?[4]u8 = null,
    i: ?[4]u8 = .{ 1, 2, 3, 4 },
    j: ?[*:0]const u8 = "x",
    k: ?anyerror = null,
    l: ?void = {},
    m: ?*anyopaque = null,
    n: ?struct { u8, ?u8 } = .{ 1, null },
    o: ?[2]?*u8 = .{ null, null },
    q: ?@Vector(4, u8) = null,
    r: ?packed struct { x: u8 } = .{ .x = 1 },
    size: u8 = 0,
};
var types: Types = .{};

pub fn main() u8 {
    types.size = 1;
    if (types.e) |_| return 1;
    if (types.g) |_| return 1;
    return types.size;
}
