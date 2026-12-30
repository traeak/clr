var pair: struct { u8, ?*u8 } = .{ 1, null };

pub fn main() u8 {
    return pair[1].?.*;
}
