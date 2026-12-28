const std = @import("std");

const Node = struct { next: ?*Node, value: u8 };

// The list is empty, so the loop body never runs.
pub fn main() u8 {
    var head: ?*Node = null;
    _ = &head;
    var sum: u8 = 0;
    var node = head;
    while (node) |n| : (node = n.next) sum +%= n.value;
    return sum;
}
