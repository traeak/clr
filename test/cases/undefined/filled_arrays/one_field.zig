const Point = struct { x: u8, y: u8 };

pub fn main() u8 {
    var points: [16]Point = undefined;
    for (&points) |*point| point.x = 1;
    return points[3].y;
}
