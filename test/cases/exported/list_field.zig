const Node = struct { value: ?*i32, next: ?*Node };
export fn sum(list: ?*Node) i32 {
    var total: i32 = 0;
    var node = list;
    while (node) |n| : (node = n.next) total += n.value.?.*;
    return total;
}
