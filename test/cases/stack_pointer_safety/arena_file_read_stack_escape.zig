// Minimal repro for stack pointer escape false positive
// Matches vendor wrapper pattern: ArenaAllocator + file read
const std = @import("std");

pub fn main(init: std.process.Init) u8 {
    // Use arena allocator like vendor wrapper
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Read file - internally uses ArrayList which calls clearAndFree
    const file = std.Io.Dir.cwd().openFile(init.io, "/etc/hostname", .{}) catch return 1;
    defer file.close(init.io);

    // allocRemaining uses ArrayList internally, triggers clearAndFree
    var reader = file.reader(init.io, &.{});
    const contents = reader.interface.allocRemaining(allocator, .limited(1024)) catch return 1;
    _ = contents;

    return 0;
}
