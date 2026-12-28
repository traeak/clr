const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(init.io, .{ .mode = .dgram });
    socket.close(init.io);
    socket.close(init.io); // ERROR: double-close
}
