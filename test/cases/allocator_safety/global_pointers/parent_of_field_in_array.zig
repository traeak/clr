const Inner = struct { a: u32 = 0, b: u32 = 0 };
var inners: [2]Inner = @splat(.{});

fn parent(field: *u32) *Inner {
    return @fieldParentPtr("b", field);
}

pub fn main() u8 {
    parent(&inners[1].b).a = 1;
    return @truncate(inners[1].a);
}
