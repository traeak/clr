const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
var first: Node = .{ .next = &middle };
var middle: Node = .{ .next = &last };
var last: Node = .{};

pub fn main() u8 {
    var total: u8 = 0;
    var node: ?*Node = first.next;
    while (true) {
        const current = node orelse break;
        total +%= current.value;
        node = current.next;
    }
    return total;
}
