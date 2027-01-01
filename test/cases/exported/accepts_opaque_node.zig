//! Only the body of the function mentions Node.
const Node = struct { next: ?*Node, children: [2]?*Node, value: u8 };

export fn value(data: *anyopaque) u8 {
    const node: *Node = @ptrCast(@alignCast(data));
    const next = node.next orelse return node.value;
    const child = next.children[1] orelse return 0;
    return child.value;
}
