const Inner = struct { value: u8 };
const Outer = struct { inner: Inner, other: u8 };

fn inner(outer: *Outer) *Inner {
    return &outer.inner;
}

fn find(number: u8) *Inner {
    var outer: Outer = .{ .inner = .{ .value = number }, .other = 1 };
    return inner(&outer);
}

pub fn main() u8 {
    return find(4).value;
}
