var x: u8 = 0;
var y: u8 = 0;
const targets = [_]*u8{ &x, &y };

fn runtime(value: usize) usize {
    var copy = value;
    _ = &copy;
    return copy;
}

pub fn main() u8 {
    targets[runtime(1)].* = 3;
    for (targets) |target| target.* += 1;
    return y;
}
