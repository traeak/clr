//! A list of C memory in a global, like the commands of a console.
const Command = extern struct { next: ?*Command, name: [*c]u8, id: c_int };
var commands: ?*Command = null;

extern fn allocate(size: c_int) ?*anyopaque;
extern fn copyText(text: [*c]const u8) [*c]u8;
extern fn release(memory: ?*anyopaque) void;
extern fn compare(a: [*c]const u8, b: [*c]const u8) c_int;

export fn add(name: [*c]const u8, id: c_int) void {
    var command = commands;
    while (command) |c| : (command = c.next) {
        if (compare(name, c.name) == 0) return;
    }
    const c: *Command = @ptrCast(@alignCast(allocate(@sizeOf(Command))));
    c.name = copyText(name);
    c.id = id;
    c.next = commands;
    commands = c;
}

export fn remove(name: [*c]const u8) void {
    var back: *?*Command = &commands;
    while (back.*) |c| : (back = &c.next) {
        if (compare(name, c.name) == 0) {
            back.* = c.next;
            if (c.name != null) release(c.name);
            release(c);
            return;
        }
    }
}
