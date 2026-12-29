const Point = struct { x: u8 = 0, y: u8 = 0 };
var point: Point = .{};
var cursor: *u8 = &point.y;

fn parent(field: *u8) *Point {
    return @alignCast(@fieldParentPtr("y", field));
}

pub fn main() u8 {
    cursor.* = 2;
    parent(&point.y).x = 1;
    return point.x;
}
