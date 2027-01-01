const Value = union(enum) { number: i32, pointer: *i32 };
const Raw = extern union { number: i32, real: f32 };
const Holder = struct { value: Value };
export fn tagged(value: *const Value) i32 {
    return switch (value.*) {
        .number => |n| n,
        .pointer => |p| p.*,
    };
}
export fn raw(value: *const Raw) i32 {
    return value.number;
}
export fn nested(holder: *const Holder) i32 {
    return if (holder.value == .number) holder.value.number else 0;
}
