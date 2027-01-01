const std = @import("std");
const Node = struct { value: i32, next: ?*Node };
const a = std.heap.page_allocator;
export fn sum(list: ?*Node) i32 {
    var total: i32 = 0;
    var node = list;
    while (node) |n| : (node = n.next) total += n.value;
    return total;
}
export fn destroyAll(list: ?*Node) void {
    var node = list;
    while (node) |n| {
        node = n.next;
        a.destroy(n);
    }
}
export fn push(list: *?*Node) void {
    const node = a.create(Node) catch return;
    node.* = .{ .value = 1, .next = list.* };
    list.* = node;
}
export fn third(node: *const Node) i32 {
    const second = node.next orelse return 0;
    const next = second.next orelse return 0;
    return next.value;
}
