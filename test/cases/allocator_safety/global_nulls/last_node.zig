const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
var first: Node = .{ .next = &second };
var second: Node = .{ .next = &third };
var third: Node = .{};

pub fn main() u8 {
    var node: *Node = first.next.?;
    while (node.next) |next| node = next;
    return node.value;
}
