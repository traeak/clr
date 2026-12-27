var calls: u8 = 0;
var sink: u8 = 0;

fn next() ?u8 {
    calls +%= 1;
    if (calls > 2) return null;
    return calls;
}

pub fn main() u8 {
    var x: u8 = undefined;
    _ = &x;
    while (true) {
        if (next()) |value| {
            sink = value;
        } else {
            sink = x;
        }
    }
}
