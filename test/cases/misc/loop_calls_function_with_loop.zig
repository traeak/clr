// Both functions have their loop at the same place, but take their parameters in another order.
fn inner(count: u8, total: *u8) void {
    var i: u8 = 0;
    while (i < count) : (i += 1) {
        total.* +%= 1;
    }
}

fn outer(total: *u8, count: u8) void {
    var i: u8 = 0;
    while (i < count) : (i += 1) {
        inner(i, total);
    }
}

pub fn main() u8 {
    var total: u8 = 0;
    outer(&total, 3);
    return total - total;
}
