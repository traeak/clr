fn Numbered(comptime n: u32) type {
    return struct {
        var value: u32 = n;
    };
}

var config: struct { a: u32 = 1, b: u32 = 2, c: u32 = 3 } = .{};

fn add(to: *u32, value: u32) void {
    to.* +%= value;
}

fn set(part: *u32) void {
    part.* = 4;
}

pub fn main() u8 {
    @setEvalBranchQuota(4000);
    var sum: u32 = 0;
    comptime var n = 0;
    inline while (n < 1100) : (n += 1) add(&sum, Numbered(n).value);
    set(&config.b);
    return if (config.b == sum) 1 else 0;
}
