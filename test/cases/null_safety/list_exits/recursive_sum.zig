const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

fn sum(node: ?*Node) u8 {
    const current = node orelse return 0;
    return current.value +% sum(current.next);
}

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    return sum(&first);
}
