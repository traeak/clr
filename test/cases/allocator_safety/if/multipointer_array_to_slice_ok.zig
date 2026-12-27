// Converting a pointer with two possible arrays to a slice keeps both candidates.
pub fn main() u8 {
    var first: [4]u8 = .{ 1, 2, 3, 4 };
    var second: [4]u8 = .{ 5, 6, 7, 8 };
    var choose_first = true;
    _ = &choose_first;

    const array_ptr: *[4]u8 = if (choose_first) &first else &second;
    const slice: []u8 = array_ptr;
    return slice[1];
}
