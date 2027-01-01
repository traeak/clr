const Foo = struct { x: i32, next: ?*Foo };
const State = struct { first: ?*Foo = null, size: ?i32 = null, items: ?[*]Foo = null };
var last: ?*Foo = null;
var number: ?i32 = null;
var state: State = .{};
var slots: [4]?*Foo = @splat(null);
var callback: ?*const fn (i32) callconv(.c) i32 = null;
extern var c_last: ?*anyopaque;
extern var c_number: ?*i32;
export fn getField() i32 {
    return last.?.x;
}
export fn getNumber() i32 {
    return number.?;
}
export fn getFromStruct() i32 {
    return state.first.?.x + state.size.?;
}
export fn getItem(i: usize) i32 {
    return state.items.?[i].x;
}
export fn getSlot(i: usize) i32 {
    return slots[i].?.x + slots[1].?.x;
}
export fn getConst() i32 {
    const foo = last;
    return foo.?.x;
}
export fn getVar() i32 {
    var foo = last;
    foo.?.x += 1;
    return foo.?.x;
}
export fn getInBranch(flag: bool) i32 {
    if (flag) return last.?.x;
    return 0;
}
export fn getInLoop(n: usize) i32 {
    var total: i32 = 0;
    for (0..n) |_| total += last.?.x;
    return total;
}
export fn getThroughPointer() i32 {
    const s = &state;
    return s.first.?.x;
}
export fn call() i32 {
    return callback.?(1);
}
export fn getExtern() i32 {
    return c_number.?.* + @as(*i32, @ptrCast(@alignCast(c_last.?))).*;
}
export fn setNumber() void {
    last.?.x = number.?;
    c_number.?.* = 1;
}
fn read(foo: ?*Foo) i32 {
    return foo.?.x;
}
fn current() ?*Foo {
    return last;
}
export fn getWithHelper() i32 {
    return read(last);
}
export fn getFromHelper() i32 {
    return current().?.x;
}
