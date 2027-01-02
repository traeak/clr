const Inner = struct { value: u8 };
const Outer = struct { inner: Inner, other: u8 };

fn find(number: u8) *Inner {
    var outer: Outer = .{ .inner = .{ .value = number }, .other = 1 };
    return &outer.inner;
}

pub fn main() u8 {
    return find(4).value;
}
