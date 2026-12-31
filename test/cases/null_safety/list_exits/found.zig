const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn find(start: ?*Node, value: u8) ?*Node {
    var node = start;
    while (node) |current| : (node = current.next) {
        if (current.value == value) return current;
    }
    return null;
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    const node = find(&first, 1) orelse return 1;
    return node.value;
}
