const std = @import("std");
const a = std.heap.page_allocator;
fn condition() bool {
    var value = true;
    _ = &value;
    return value;
}
const Box = struct { item: ?*u8, other: ?*u8 };
fn get(box: *Box) u8 {
    const first = box.item orelse return 0;
    const second = box.other orelse return 0;
    var sum: u8 = first.*;
    sum += second.*;
    return sum;
}
fn make() ?*u8 {
    if (condition()) return null;
    const p = a.create(u8) catch return null;
    p.* = 1;
    return p;
}
pub fn main() u8 {
    var box: Box = .{ .item = make(), .other = make() };
    const r = get(&box);
    if (box.item) |i| a.destroy(i);
    if (box.other) |i| a.destroy(i);
    return r;
}
