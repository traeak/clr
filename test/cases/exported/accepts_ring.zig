const Link = struct { next: ?*Link = null, prev: ?*Link = null, value: i32 = 0 };
var head: Link = .{};
var items: [8]Link = @splat(.{});

export fn reset() void {
    head.next = &head;
    head.prev = &head;
    for (&items) |*item| insert(item);
}
fn insert(link: *Link) void {
    link.next = head.next;
    link.prev = &head;
    if (head.next) |next| next.prev = link;
    head.next = link;
}
export fn remove(index: u32) i32 {
    if (index >= items.len) return 0;
    const link = &items[index];
    if (link.prev) |prev| prev.next = link.next;
    if (link.next) |next| next.prev = link.prev;
    link.next = null;
    return link.value;
}
