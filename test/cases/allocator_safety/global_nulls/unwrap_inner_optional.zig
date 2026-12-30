const Holder = struct { item: ??u8 = @as(?u8, null) };
var holder: Holder = .{};

pub fn main() u8 {
    return holder.item.?.?;
}
