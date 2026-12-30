const Point = struct { x: u8 = 0, y: u8 = 0 };
const Cursor = struct { at: *u8 };
var point: Point = .{};
var cursor: Cursor = .{ .at = &point.y };

pub fn main() u8 {
    const parent: *Point = @alignCast(@fieldParentPtr("y", cursor.at));
    parent.x = 1;
    return point.x;
}
