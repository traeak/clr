const Group = struct {
    items: []const ?*const u8,
    count: usize,
};

pub fn main() u8 {
    var value: u8 = 1;
    _ = &value;
    const items = [_]?*const u8{ &value, null };
    var len: usize = 2;
    _ = &len;
    const group = Group{ .items = items[0..len], .count = len };
    for (group.items) |item| {
        if (item) |pointer| {
            if (pointer.* == 7) return 1;
        }
    }
    return 0;
}
