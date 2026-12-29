const Inner = struct { a: u32 = 0, b: u32 = 0 };
var numbers: [2]u32 = @splat(0);
var cursor: *u32 = &numbers[1];

fn parent(field: *u32) *Inner {
    return @fieldParentPtr("b", field);
}

pub fn main() u8 {
    return @truncate(parent(cursor).a);
}
