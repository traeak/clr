const Value = union(enum) { int: i32, float: f32 };

var global: Value = .{ .float = 3.14 };

pub fn main() u8 {
    switch (global) {
        .int => {},
        .float => global = .{ .int = 1 },
    }
    const float = global.float; // ERROR: the only case that can run stored an int
    _ = float;
    return 0;
}
