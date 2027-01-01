const Vector = @Vector(4, u8);

pub fn main() u8 {
    var set: Vector = @splat(1);
    _ = &set;
    var unset: Vector = undefined;
    _ = &unset;
    return @intFromBool(@reduce(.Or, set == unset));
}
