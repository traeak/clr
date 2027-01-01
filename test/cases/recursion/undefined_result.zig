fn last(n: u32) u32 {
    var result: u32 = undefined;
    if (n == 0) return result;
    result = 1;
    return last(n - 1);
}
pub fn main() u8 {
    var n: u32 = 3;
    _ = &n;
    return @intCast(last(n));
}
