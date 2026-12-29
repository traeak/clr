const Point = struct { x: u8 = 0, y: u8 = 0 };
var point: Point = .{};
var cursor: *u8 = &point.y;

pub fn main() u8 {
    const parent: *Point = @alignCast(@fieldParentPtr("y", cursor));
    parent.x = 1;
    return point.x;
}
