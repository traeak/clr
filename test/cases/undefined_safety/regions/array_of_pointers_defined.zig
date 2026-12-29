// Tests array of pointers - setting one element doesn't define the others
pub fn main() u8 {
    var val: u8 = 42;
    var ptrs: [3]*u8 = undefined;
    ptrs[1] = &val;
    return ptrs[0].*; // ERROR: only ptrs[1] is set
}
