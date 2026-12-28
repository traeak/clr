// The cases for variants that the union doesn't hold can't run, so they don't change what it holds.
const Value = union(enum) {
    int: i32,
    float: f32,
    boolean: bool,
};

fn inspect(value: *Value) void {
    switch (value.*) {
        .int => {},
        .float => {},
        .boolean => {},
    }
}

pub fn main() u8 {
    var value: Value = .{ .float = 3.14 };
    switch (value) {
        .int => {},
        .float => {},
        .boolean => {},
    }
    inspect(&value);
    return if (value.float > 1) 0 else 1;
}
