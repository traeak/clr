// CLR assumes that C code left something in all of these, and has to take it into account in every branch.
const Player = extern struct {
    next: ?*Player,
    target: ?*Player,
    leader: ?*Player,
    enemy: ?*Player,
    owner: ?*Player,
    name: [*c]u8,
};
var world: struct { first: Player, last: Player, best: Player, worst: Player } = undefined;
var previous: struct { first: Player, last: Player, best: Player, worst: Player } = undefined;
var text: [64]u8 = undefined;

export fn escape(source: [*:0]const u8) [*]const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (source[i] != 0 and n < text.len - 3) : (i += 1) {
        if (source[i] == '\n') {
            text[n] = '\\';
            text[n + 1] = 'n';
            n += 2;
        } else if (source[i] == '"') {
            text[n] = '\'';
            n += 1;
        } else if (source[i] >= ' ') {
            text[n] = source[i];
            n += 1;
        }
    }
    text[n] = 0;
    return &text;
}
export fn nextPlayer() ?*Player {
    if (world.first.next) |player| return player;
    return previous.first.next;
}
