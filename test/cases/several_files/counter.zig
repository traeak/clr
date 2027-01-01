//! Imported by the other programs in this directory

pub var total: u32 = 0;
pub var item: ?*u32 = null;
pub var unset: u32 = undefined;

pub fn add(n: u32) void {
    total += n;
}
