const Value = union(enum) {
    int: u32,
    float: f32,
};

fn read(value: Value) f32 {
    return value.float;
}

pub fn main() u8 {
    var n: u32 = 2;
    _ = &n;
    return if (read(.{ .int = n }) > 1.0) 0 else 1;
}
