const std = @import("std");

pub fn main() u8 {
    const allocator = std.heap.page_allocator;
    const first = allocator.create(u8) catch return 1;
    const second = allocator.create(u8) catch {
        allocator.destroy(first);
        return 2;
    };
    const other = allocator.create(u8) catch {
        allocator.destroy(first);
        allocator.destroy(second);
        return 5;
    };
    other.* = 3;
    first.* = 1;
    second.* = 2;

    var map = std.AutoHashMap(u8, *u8).init(allocator);
    defer map.deinit();
    map.put(1, first) catch {
        allocator.destroy(first);
        allocator.destroy(second);
        allocator.destroy(other);
        return 3;
    };
    map.put(2, second) catch {
        allocator.destroy(first);
        allocator.destroy(second);
        allocator.destroy(other);
        return 4;
    };

    var values = map.valueIterator();
    while (values.next()) |_| {
        allocator.destroy(other);
    }
    allocator.destroy(first);
    allocator.destroy(second);
    return 0;
}
