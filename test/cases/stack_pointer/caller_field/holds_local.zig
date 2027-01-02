const Inner = struct { buffer: []u8 };
const Log = struct { w: Inner = undefined };

fn open(log: *Log) *Inner {
    var buffer: [8]u8 = .{ 1, 2, 3, 4, 5, 6, 7, 8 };
    log.w = .{ .buffer = &buffer };
    return &log.w;
}

pub fn main() u8 {
    var log: Log = .{};
    return open(&log).buffer[2];
}
