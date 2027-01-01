const std = @import("std");
const Foo = struct { x: i32, data: ?*u8 };
const a = std.heap.page_allocator;
var kept: ?*u8 = null;
export fn keep() void {
    kept = a.create(u8) catch null;
}
export fn fill(foo: *Foo) void {
    foo.data = a.create(u8) catch null;
}
export fn replace(foo: *Foo) void {
    if (foo.data) |old| a.destroy(old);
    foo.data = a.create(u8) catch null;
}
export fn release() void {
    if (kept) |k| a.destroy(k);
    kept = null;
}
export fn unlink(foo: *Foo) void {
    foo.data = null;
}
