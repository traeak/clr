const Client = extern struct { id: i32, next: ?*Client };
extern var last: ?*Client;
export fn nextId() i32 {
    return last.?.next.?.id;
}
