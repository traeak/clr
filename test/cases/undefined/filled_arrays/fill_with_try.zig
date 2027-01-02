const Reader = struct {
    data: []const u8,
    at: usize = 0,

    fn byte(reader: *Reader) error{End}!u8 {
        if (reader.data.len <= reader.at) return error.End;
        defer reader.at += 1;
        return reader.data[reader.at];
    }
};

fn sum(data: []const u8, wide: bool) error{End}!u8 {
    var reader: Reader = .{ .data = data };
    var x: [16]u8 = undefined;
    for (&x) |*w| {
        w.* = if (wide) try reader.byte() else (try reader.byte()) & 15;
    }
    return x[3] & x[12];
}

pub fn main() u8 {
    const data: [20]u8 = @splat(1);
    var wide = true;
    _ = &wide;
    return sum(&data, wide) catch 0;
}
