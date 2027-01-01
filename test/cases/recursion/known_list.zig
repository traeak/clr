const Node = struct { next: ?*Node = null, value: u8 = 1 };

// CLR knows where this list ends, so it follows it further than a recursion that it knows nothing about.
fn last(node: *Node, flag: *const bool) u8 {
    if (flag.*) return 0;
    if (node.next) |next| return last(next, flag);
    return node.value;
}
pub fn main() u8 {
    var flag = false;
    _ = &flag;
    var f: Node = .{ .value = undefined };
    var e: Node = .{ .next = &f };
    var d: Node = .{ .next = &e };
    var c: Node = .{ .next = &d };
    var b: Node = .{ .next = &c };
    var a: Node = .{ .next = &b };
    return last(&a, &flag);
}
