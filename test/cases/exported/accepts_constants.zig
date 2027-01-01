const Entry = struct { value: i32, next: ?*const Entry };
const last = Entry{ .value = 2, .next = null };
const table = [_]Entry{ .{ .value = 1, .next = &last }, .{ .value = 2, .next = &last } };
export fn lookup() i32 {
    return table[0].value + table[1].next.?.value;
}
