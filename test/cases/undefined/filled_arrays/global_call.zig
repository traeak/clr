var g: [16]u8 = undefined;
fn set() void {
    g[0] = 1;
}
pub fn main() u8 {
    for (0..16) |_| set();
    return g[3];
}
