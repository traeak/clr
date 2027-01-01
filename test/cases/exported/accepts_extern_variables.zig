const Client = extern struct { id: i32, next: ?*Client, name: [8]u8 };
extern var counter: c_int;
extern var client: Client;
extern var clients: [*c]Client;
extern var last: ?*Client;
extern const limits: [4]c_int;

export fn count() c_int {
    counter += 1;
    return counter;
}
export fn clientId() i32 {
    client.name[0] = 'a';
    return client.id + client.name[1];
}
export fn clientAt(i: usize) i32 {
    return clients[i].id + limits[1];
}
export fn lastId() i32 {
    if (last == null) return 0;
    return last.?.id;
}
export fn nextId() i32 {
    const next = client.next orelse return 0;
    return next.id;
}
