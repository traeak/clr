const Holder = struct { table: *[16]u8 };

fn setFirst(holder: *const Holder) void {
    holder.table[0] = 1;
}

pub fn main() u8 {
    var x: [16]u8 = undefined;
    const holder: Holder = .{ .table = &x };
    for (0..16) |_| setFirst(&holder);
    return x[3];
}
