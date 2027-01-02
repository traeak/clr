const Inner = struct { buffer: []u8, end: usize };
const Log = struct {
    buf: [64]u8 = undefined,
    w: Inner = undefined,

    fn writer(l: *Log) *Inner {
        l.w = .{ .buffer = &l.buf, .end = 0 };
        return &l.w;
    }
};

pub fn main() u8 {
    var log: Log = .{};
    const w = log.writer();
    return @intCast(w.end);
}
