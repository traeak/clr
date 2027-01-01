const Color = enum(c_int) { red, green };
const Foo = extern struct { x: i32, name: [*:0]const u8, next: ?*Foo };
export fn plain(a: i32, b: f32, c: bool, d: Color) i32 {
    return if (c and d == .red and b > 1) a else 0;
}
export fn single(foo: *const Foo) i32 {
    return foo.x + foo.name[0];
}
export fn many(items: [*]const i32, n: usize) i32 {
    var total: i32 = 0;
    for (items[0..n]) |item| total += item;
    return total;
}
export fn cPointer(items: [*c]const i32, n: usize) i32 {
    var total: i32 = items.*;
    for (0..n) |i| total += items[i];
    return total;
}
export fn cStruct(foo: [*c]Foo) i32 {
    foo.*.x = 2;
    return foo[0].x;
}
export fn write(out: *i32, foo: *Foo) void {
    out.* = 1;
    foo.* = .{ .x = 1, .name = "a", .next = null };
}
export fn checked(foo: ?*const Foo) i32 {
    const f = foo orelse return 0;
    return if (f.next) |next| next.x else f.x;
}
