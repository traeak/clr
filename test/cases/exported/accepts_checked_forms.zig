const Foo = extern struct { x: i32, p: ?*i32, next: ?*Foo };
var last: ?*Foo = null;
var number: ?i32 = null;
export fn getReturn(f: ?*Foo) i32 {
    if (f == null) return 0;
    return f.?.x;
}
export fn getReturnValue(f: ?*i32) i32 {
    if (f == null) return 0;
    return f.?.*;
}
export fn getIf(f: ?*Foo) i32 {
    if (f != null) return f.?.x;
    return 0;
}
export fn getIfValue(f: ?*i32) i32 {
    if (f != null) return f.?.*;
    return 0;
}
export fn getField(f: *Foo) i32 {
    if (f.p != null) return f.p.?.*;
    return 0;
}
export fn getField2(f: *Foo) i32 {
    if (f.next == null) return 0;
    return f.next.?.x;
}
export fn getGlobal() i32 {
    if (last == null) return 0;
    return last.?.x;
}
export fn getNumber() i32 {
    if (number == null) return 0;
    return number.?;
}
export fn getAnd(f: ?*Foo) i32 {
    if (f != null and f.?.x > 0) return 1;
    return 0;
}
export fn getOr(f: ?*Foo) i32 {
    if (f == null or f.?.x < 0) return 1;
    return f.?.x;
}
export fn getCapture(f: ?*Foo) i32 {
    return if (f) |p| p.x else 0;
}
export fn getWhile(f: ?*Foo) i32 {
    var n = f;
    var t: i32 = 0;
    while (n != null) {
        t += n.?.x;
        n = n.?.next;
    }
    return t;
}
export fn getTwo(f: ?*Foo, g: ?*Foo) i32 {
    if (f == null or g == null) return 1;
    return f.?.x + g.?.x;
}
export fn getSet(f: ?*Foo) i32 {
    var n = f;
    if (n == null) n = last;
    if (n == null) return 0;
    return n.?.x;
}
export fn getCapturePtr(f: *Foo) i32 {
    if (f.next) |*p| return p.*.x;
    return 0;
}
fn read(f: ?*Foo) i32 {
    return f.?.x;
}
export fn getPassedOn(f: ?*Foo) i32 {
    if (f == null) return 0;
    return read(f);
}
