pub fn main() u8 {
    var c = true;
    _ = &c;
    var x: ?u8 = null;
    if (c) x = 5;
    // null or 5, depending on c
    return x.?;
}
