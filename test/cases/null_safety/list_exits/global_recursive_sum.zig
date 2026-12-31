const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
var first: Node = .{ .next = &middle };
var middle: Node = .{ .next = &last };
var last: Node = .{};

fn sum(node: ?*Node) u8 {
    const current = node orelse return 0;
    return current.value +% sum(current.next);
}

pub fn main() u8 {
    return sum(first.next);
}
