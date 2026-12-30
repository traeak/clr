var a: u8 = 1;
var slots = [_]?*u8{ &a, null };

pub fn main() u8 {
    return slots[1].?.*;
}
