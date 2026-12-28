const Shape = union(enum) {
    circle: u32,
    rect: struct { w: u32, h: u32 },
};

fn area(shape: Shape) u32 {
    return switch (shape) {
        .circle => |r| r * r * 3,
        .rect => |s| s.w * s.h,
    };
}

pub fn main() u8 {
    var side: u32 = 2;
    _ = &side;
    const total = area(.{ .rect = .{ .w = side, .h = 3 } }) + area(.{ .circle = side });
    return if (total == 18) 0 else 1;
}
