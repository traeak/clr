const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn sum(start: *Node) u8 {
    var total: u8 = 0;
    var node: ?*Node = start;
    while (true) {
        const current = node orelse return total;
        total +%= current.value;
        node = current.next;
    }
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    return sum(&first);
}
