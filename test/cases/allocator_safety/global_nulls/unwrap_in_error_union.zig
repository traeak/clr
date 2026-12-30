var item: anyerror!?u8 = null;

pub fn main() u8 {
    const value = item catch return 1;
    return value.?;
}
