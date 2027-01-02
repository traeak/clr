const Buffer = struct {
    bytes: [16]u8,
    used: usize,

    fn add(buffer: *Buffer) u8 {
        buffer.bytes[buffer.used] = 1;
        return 2;
    }
};
pub fn main() u8 {
    var buffer: Buffer = undefined;
    buffer.used = 0;
    var x: [16]u8 = undefined;
    for (&x) |*w| w.* = buffer.add();
    return buffer.bytes[12];
}
