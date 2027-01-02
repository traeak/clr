const Node = struct { next: ?*Node = null, prev: ?*Node = null, value: u8 = undefined };
fn link(a: *Node, b: *Node) void {
    a.next = b;
    b.prev = a;
    b.next = a;
    a.prev = b;
}
pub fn main() u8 {
    var a: Node = .{};
    var b: Node = .{};
    link(&a, &b);
    const copy = a;
    return copy.value;
}
