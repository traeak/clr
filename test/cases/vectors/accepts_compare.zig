const Vector = @Vector(4, u8);

pub fn main() u8 {
    var first: Vector = @splat(1);
    _ = &first;
    var second: Vector = @splat(2);
    _ = &second;
    return @intFromBool(@reduce(.Or, first == second));
}
