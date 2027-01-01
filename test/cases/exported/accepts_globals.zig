const Foo = struct { x: i32, ready: bool };
var count: i32 = undefined;
var foo: Foo = undefined;
var current: *Foo = undefined;
var items: []i32 = &.{};
export fn init() void {
    count = 0;
    foo = .{ .x = 1, .ready = true };
    current = &foo;
}
export fn read() i32 {
    return count + foo.x + current.x;
}
export fn readItems() i32 {
    var total: i32 = 0;
    for (items) |item| total += item;
    return total;
}
