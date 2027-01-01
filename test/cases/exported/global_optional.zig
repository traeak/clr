const Foo = struct { x: i32, next: ?*Foo };
var last: ?*Foo = null;
export fn set(foo: *Foo) void {
    last = foo;
}
export fn getNext() i32 {
    return last.?.next.?.x;
}
export fn getCleared() i32 {
    last = null;
    return last.?.x;
}
fn read(foo: ?*Foo) i32 {
    return foo.?.x;
}
export fn getPassed(foo: ?*Foo) i32 {
    return read(last) + read(foo);
}
