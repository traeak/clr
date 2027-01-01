const Foo = extern struct { x: i32, p: ?*i32, next: ?*Foo };
var last: ?*Foo = null;
var number: ?i32 = null; const Bar = struct { n: ?i32 };
export fn getPtr(f: ?*Foo) i32 {
    return f.?.x;
}
export fn getValue(f: ?*i32) i32 {
    return f.?.*;
}
export fn getField(f: *Foo) i32 {
    return f.p.?.*;
}
export fn getField2(f: *Foo) i32 {
    return f.next.?.x;
}
export fn getGlobal() i32 {
    return last.?.next.?.x;
}
export fn getNumber(b: *Bar) i32 {
    return b.n.?;
}
export fn getNegated(f: ?*Foo) i32 {
    if (f != null) return 0;
    return f.?.x;
}
export fn getAfterLog(f: ?*Foo) i32 {
    if (f == null) number = 1;
    return f.?.x;
}
export fn getInBranch(f: *Foo, flag: bool) i32 {
    if (flag) return f.p.?.*;
    return 0;
}
