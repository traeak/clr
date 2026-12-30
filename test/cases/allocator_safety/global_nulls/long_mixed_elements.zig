var a: u8 = 1;
var slots: [41]?*u8 = start();

fn start() [41]?*u8 {
    var result: [41]?*u8 = @splat(null);
    result[40] = &a;
    return result;
}

pub fn main() u8 {
    var total: u8 = 0;
    for (&slots) |slot| {
        if (slot) |pointer| total +%= pointer.*;
    }
    return total;
}
