const std = @import("std");
const File = opaque {};
const Event = union(enum) { none, key: i32 };
const Entry = struct { size: u32, event: Event };
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*File;
extern fn fread(ptr: [*]u8, size: usize, n: usize, file: *File) usize;
extern fn fclose(file: *File) c_int;
extern fn getNames(count: *c_int) [*c]const [*c]const u8;
extern fn findEntry(result: **Entry) c_int;

export fn firstByte(path: [*:0]const u8) i32 {
    const file = fopen(path, "rb") orelse return -1;
    defer _ = fclose(file);
    var buffer: [16]u8 = undefined;
    if (fread(&buffer, 1, buffer.len, file) != buffer.len) return -1;
    return buffer[0];
}
export fn lastName() u8 {
    var count: c_int = undefined;
    const names = getNames(&count);
    if (count == 0) return 0;
    return names[@intCast(count - 1)][0];
}
export fn entrySize() u32 {
    var entry: *Entry = undefined;
    if (findEntry(&entry) == 0) return 0;
    return entry.size;
}
export fn freeEntry(entry: *Entry) void {
    std.heap.c_allocator.destroy(entry);
}
export fn sum(data: ?*anyopaque, len: usize) u32 {
    const bytes = @as([*]const u8, @ptrCast(data orelse return 0))[0..len];
    var total: u32 = 0;
    for (bytes) |byte| total += byte;
    return total;
}
