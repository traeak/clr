//! Memory that C functions return on some paths only
const Item = extern struct { next: ?*Item, count: c_int, name: [*c]u8 };
extern fn allocate(size: c_int) ?*anyopaque;
extern fn fail(level: c_int, text: [*c]const u8, ...) noreturn;
var first: ?*Item = null;

fn tooLarge() noreturn {
    fail(1, "too large: %s", "x");
}
fn many(comptime T: type, n: usize) [*]T {
    const bytes = @import("std").math.mul(usize, n, @sizeOf(T)) catch tooLarge();
    if (1 << 30 < bytes) tooLarge();
    return @ptrCast(@alignCast(allocate(@intCast(bytes)) orelse tooLarge()));
}

export fn create(n: usize) c_int {
    const items = many(Item, n);
    items[0].count = 2;
    return items[0].count;
}
export fn getFirst(reset: bool) c_int {
    if (first == null or reset) {
        const item: *Item = @ptrCast(@alignCast(allocate(@sizeOf(Item)) orelse return 0));
        item.next = first;
        item.count = 1;
        first = item;
    }
    const item = first orelse return 0;
    if (item.count > 3) item.count -= 1;
    return item.count;
}
export fn rename(item: *Item, long: bool) u8 {
    if (long) item.name = @ptrCast(allocate(100) orelse return 0);
    return item.name[0];
}
fn manyUnchecked(n: usize) [*]c_int {
    if (1000 < n) tooLarge();
    return @ptrCast(@alignCast(allocate(@intCast(n * 4))));
}
export fn createNumbers(n: usize) c_int {
    const numbers = manyUnchecked(n);
    for (numbers[0..n]) |*number| number.* = 1;
    return numbers[0];
}
export fn createItem(count: c_int) ?*Item {
    const item: *Item = @ptrCast(@alignCast(allocate(@sizeOf(Item))));
    item.count = count;
    item.next = first;
    return item;
}
export fn nameOf(item: *Item) u8 {
    if (item.name) |name| return name[0];
    const name = item.name orelse return 0;
    return name[1];
}
extern fn currentHandle(kind: c_int) ?*anyopaque;
extern fn useHandle(handle: ?*anyopaque) void;
export fn selectHandle(kind: c_int) void {
    var handle: ?*anyopaque = null;
    switch (kind) {
        1 => handle = currentHandle(1),
        2 => if (currentHandle(2)) |other| {
            handle = other;
        },
        else => useHandle(null),
    }
    if (handle != null) useHandle(handle);
}
const Request = extern struct { kind: c_int, size: c_int, handle: *anyopaque };
extern fn send(request: *Request) c_int;
fn request(kind: c_int, handle: *anyopaque) c_int {
    var message: Request = .{ .kind = kind, .size = 0, .handle = handle };
    return send(&message);
}
export fn sendRequest(kind: c_int, handle: *anyopaque) c_int {
    var result: c_int = 0;
    if (kind != 0) {
        const message: Request = .{ .kind = kind, .size = 1, .handle = handle };
        var copy = message;
        result = request(kind, handle) + send(&copy);
    }
    return result;
}
