const std = @import("std");
const Foo = struct { x: i32, data: []u8, name: ?*u8 };
const a = std.heap.page_allocator;
export fn create() ?*Foo {
    const foo = a.create(Foo) catch return null;
    foo.* = .{ .x = 1, .data = &.{}, .name = null };
    return foo;
}
export fn destroy(foo: *Foo) void {
    a.free(foo.data);
    if (foo.name) |name| a.destroy(name);
    a.destroy(foo);
}
export fn destroyOptional(foo: ?*Foo) void {
    if (foo) |f| a.destroy(f);
}
export fn freeMany(items: [*]u8, n: usize) void {
    a.free(items[0..n]);
}
