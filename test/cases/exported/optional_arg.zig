const Foo = extern struct { x: i32 };
export fn get(foo: ?*const Foo) i32 {
    return foo.?.x;
}
