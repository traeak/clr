const std = @import("std");
const allocator = std.heap.page_allocator;

fn countdown(n: u32) u32 {
    if (n == 0) return 0;
    return countdown(n - 1) + 1;
}
fn isEven(n: u32) bool {
    return if (n == 0) true else isOdd(n - 1);
}
fn isOdd(n: u32) bool {
    return if (n == 0) false else isEven(n - 1);
}
fn search(grid: *[16]u8, at: usize) void {
    if (grid[at] != 0) return;
    grid[at] = 1;
    for (0..4) |side| {
        if (at + side < grid.len) search(grid, at + side);
    }
}
fn allocate(n: u32) !u32 {
    const bytes = try allocator.alloc(u8, 4);
    defer allocator.free(bytes);
    if (n == 0) return 0;
    return try allocate(n - 1) + 1;
}
// What is known at each level doesn't say when it ends, and each level calls it twice
fn countLeaves(size: ?*const u32, n: u32) u32 {
    const leaf = size orelse return 0;
    if (n == 0) return leaf.*;
    return countLeaves(size, n - 1) + countLeaves(size, n - 1);
}
pub fn main() u8 {
    var n: u32 = 3;
    _ = &n;
    var grid: [16]u8 = @splat(0);
    search(&grid, n);
    const leaves = countLeaves(&n, n);
    const depth = allocate(n) catch return 1;
    return @intCast(countdown(n) + leaves + depth + @intFromBool(isEven(n)) + grid[2]);
}
