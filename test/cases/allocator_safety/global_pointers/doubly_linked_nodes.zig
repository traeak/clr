const Node = struct { prev: ?*@This() = null, next: ?*@This() = null, value: u8 = 1 };
var a: Node = .{ .next = &b };
var b: Node = .{ .prev = &a, .next = &c };
var c: Node = .{ .prev = &b };

pub fn main() u8 {
    var total: u8 = 0;
    var start: *Node = &a;
    _ = &start;
    var node: ?*Node = start;
    while (node) |current| {
        total +%= current.value;
        node = current.next;
    }
    return total;
}
