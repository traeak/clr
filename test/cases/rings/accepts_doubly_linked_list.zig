const std = @import("std");
const Item = struct { node: std.DoublyLinkedList.Node = .{}, value: u8 };
pub fn main() u8 {
    var list: std.DoublyLinkedList = .{};
    var a: Item = .{ .value = 1 };
    var b: Item = .{ .value = 2 };
    list.append(&a.node);
    list.append(&b.node);
    list.remove(&a.node);
    const node = list.first orelse return 1;
    const item: *Item = @fieldParentPtr("node", node);
    return item.value;
}
