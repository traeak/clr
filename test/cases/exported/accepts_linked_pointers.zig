//! C pointers are never null for CLR, so a chain of them never ends.
const Node = extern struct { next: [*c]Node, prev: [*c]Node, value: c_int };

export fn sixth(node: *Node) c_int {
    return node.next.*.next.*.next.*.next.*.next.*.next.*.value;
}
export fn unlink(node: *Node) void {
    node.next.*.prev = node.prev;
    node.prev.*.next = node.next;
}
export fn walk(first: [*c]Node, steps: usize) c_int {
    var node = first;
    for (0..steps) |_| node = node.*.next;
    return node.*.value;
}
export fn either(node: *Node, back: bool) c_int {
    const far = node.next.*.next.*.next;
    const other = if (back) node.prev else far;
    other.*.value = 1;
    return other.*.next.*.value;
}
export fn sometimes(node: *Node, deep: bool) c_int {
    const far = node.next.*.next.*.next;
    if (deep) far.*.value = 2;
    return far.*.value;
}
extern fn changed(node: *Node) void;
export fn insert(node: *Node, after: *Node) void {
    node.next = after.next;
    node.prev = after;
    after.next.*.prev = node;
    after.next = node;
    changed(node);
}
const Entry = struct { next: ?*Entry, prev: ?*Entry, value: u8 };
var start: Entry = .{ .next = null, .prev = null, .value = 1 };
extern fn changedEntry(entry: *anyopaque) void;
export fn insertEntry(entry: *Entry) u8 {
    entry.next = &start;
    entry.prev = &start;
    start.next = entry;
    start.prev = entry;
    changedEntry(entry);
    return entry.value;
}
