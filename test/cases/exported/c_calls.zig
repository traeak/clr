const File = opaque {};
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*File;
extern fn fclose(file: *File) c_int;
extern fn log(level: c_int) void;

export fn close(path: [*:0]const u8) c_int {
    const file = fopen(path, "rb");
    return fclose(file.?);
}
export fn unset() i32 {
    var value: i32 = undefined;
    _ = &value;
    log(3);
    return value + 1;
}
