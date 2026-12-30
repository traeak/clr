const Node = struct { next: ?*Node = null, item: ?*u8 = null, value: u8 = 1 };
var first: Node = .{ .next = &second };
var second: Node = .{ .next = &third };
var third: Node = .{};

var head: ?*Node = &first;

pub fn main() u8 {
    var total: u8 = 0;
    var node = head;
    while (node) |current| {
        total +%= current.value;
        node = current.next;
    }
    return total;
}
