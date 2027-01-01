//! C pointers that are constants, or null on some paths, can refer to several elements.
var token: [64]u8 = @splat(0);
var lines: c_int = 0;

fn skip(text: [*c]const u8) [*c]const u8 {
    var data = text;
    while (data[0] <= ' ') : (data += 1) {
        if (data[0] == 0) return null;
        if (data[0] == '\n') lines +%= 1;
    }
    return data;
}
export fn word(text: *[*c]const u8) [*c]u8 {
    const data = skip(text.*);
    if (data == null) {
        text.* = null;
        return &token;
    }
    token[0] = data[0];
    token[1] = data[1];
    text.* = data + 2;
    return &token;
}
fn copy(dest: [*c]u8, src: [*c]const u8, size: usize) void {
    var i: usize = 0;
    while (i < size - 1 and src[i] != 0) : (i += 1) dest[i] = src[i];
    dest[i] = 0;
}
export fn setName(dest: [*c]u8) void {
    copy(dest, "name", 8);
    copy(&token, dest, 64);
}
