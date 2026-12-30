const Config = struct { port: ?u16 = null, name: ?[]const u8 = "x" };
var config: Config = .{};

pub fn main() u8 {
    return @intCast(config.port.?);
}
