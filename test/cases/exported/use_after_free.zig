const std = @import("std");
const Foo = struct { x: i32 };
export fn readFreed(foo: *Foo) i32 {
    std.heap.page_allocator.destroy(foo);
    return foo.x;
}
