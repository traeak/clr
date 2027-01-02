const Item = struct { next: ?*Item = null, prev: ?*Item = null, number: i32 = 0, timeout: f32 = 0 };
var items: [16]Item = @splat(.{});
var used: ?*Item = null;
var unused: ?*Item = null;

fn remove(item: *Item) void {
    if (item.prev) |prev| prev.next = item.next else used = item.next;
    if (item.next) |next| next.prev = item.prev;
}
fn free(item: *Item) void {
    item.next = unused;
    unused = item;
}
fn add(item: *Item) void {
    if (used) |first| first.prev = item;
    item.prev = null;
    item.next = used;
    used = item;
}
extern fn nextNumber(number: i32) i32;

export fn update(time: f32) void {
    var at = used;
    while (at) |item| {
        at = item.next;
        if (item.timeout < time) {
            remove(item);
            free(item);
        }
    }
    var number = nextNumber(0);
    while (number != 0) : (number = nextNumber(number)) {
        at = used;
        while (at) |item| : (at = item.next) {
            if (item.number != number) continue;
            remove(item);
            free(item);
            break;
        }
        const item = unused orelse continue;
        unused = item.next;
        item.number = number;
        add(item);
    }
}
