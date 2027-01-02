const std = @import("std");
const Header = extern struct { items: [*]Item, others: [*]Other, count: c_int };
const Item = extern struct { number: c_int, valid: c_int, name: [8]u8 };
const Other = extern struct { a: c_int, b: ?*c_int, c: c_int, d: c_int, e: c_int };
extern fn getMemory(size: c_ulong) ?*anyopaque;

export fn load(index: c_int) ?*Header {
    const block: [*]u8 = @ptrCast(getMemory(1000) orelse return null);
    const header: *Header = @ptrCast(@alignCast(block));
    header.items = @ptrCast(@alignCast(block + @sizeOf(Header)));
    header.others = @ptrCast(@alignCast(@as([*]u8, @ptrCast(header.items)) + 5 * @sizeOf(Item)));
    header.count = 0;
    if (index < 0 or index >= 5) return null;
    const item = std.mem.zeroes(Item);
    header.items[@intCast(index)] = item;
    header.items[@intCast(index)].valid = 1;
    header.others[0] = std.mem.zeroes(Other);
    return header;
}
