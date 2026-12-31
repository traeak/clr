const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };

pub fn main() u8 {
    var last: Node = .{};
    var first: Node = .{ .next = &last };
    _ = .{ &first, &last };
    var total: u8 = 0;
    var node: ?*Node = &first;
    while (true) {
        const current = node orelse break;
        total +%= current.value;
        node = current.next;
    }
    return total;
}
