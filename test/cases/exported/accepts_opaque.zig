const Foo = struct { x: i32 };
export fn user(data: ?*anyopaque) i32 {
    const foo: *Foo = @ptrCast(@alignCast(data orelse return 0));
    return foo.x;
}
