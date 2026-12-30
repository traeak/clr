const Holder = struct { item: ??u8 = @as(?u8, 3) };
var holder: Holder = .{};

pub fn main() u8 {
    return holder.item.?.?;
}
