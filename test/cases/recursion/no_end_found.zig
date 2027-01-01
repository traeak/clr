// Nothing ends this recursion
fn down(count: *u32) void {
    count.* += 1;
    down(count);
}
pub fn main() u8 {
    var count: u32 = 0;
    down(&count);
    return @intCast(count);
}
