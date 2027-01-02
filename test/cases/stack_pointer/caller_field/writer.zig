const std = @import("std");

const Log = struct {
    buf: [64]u8 = undefined,
    w: std.Io.Writer = undefined,

    fn writer(l: *Log) *std.Io.Writer {
        l.w = .fixed(l.buf[0 .. l.buf.len - 1]);
        return &l.w;
    }
};

export fn run() usize {
    var log: Log = .{};
    const w = log.writer();
    return w.end;
}
