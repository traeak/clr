const Node = struct { next: ?*Node = null, prev: ?*Node = null, value: u8 = 1 };
fn link(head: *Node, node: *Node) void {
    node.next = head.next;
    node.prev = head;
    if (head.next) |next| next.prev = node;
    head.next = node;
}
fn sum(head: *Node) u8 {
    var total: u8 = 0;
    var at = head.next;
    while (at) |node| : (at = node.next) {
        if (node == head) break;
        total += node.value;
    }
    return total;
}
pub fn main() u8 {
    var head: Node = .{};
    head.next = &head;
    head.prev = &head;
    var a: Node = .{};
    var b: Node = .{};
    link(&head, &a);
    link(&head, &b);
    return sum(&head);
}
