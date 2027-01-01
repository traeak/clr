const std = @import("std");
const Foo = struct { x: i32 };
export fn destroyTwice(foo: *Foo) void {
    std.heap.page_allocator.destroy(foo);
    std.heap.page_allocator.destroy(foo);
}
