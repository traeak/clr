pub fn main() u8 {
    var number: u32 = 4;
    _ = &number;
    var buffer: [8]u8 = undefined;
    if (number == 4) @memcpy(&buffer, "fourfour") else @memcpy(&buffer, "nonenone");
    return if (buffer[2] == 'u') 0 else 1;
}
