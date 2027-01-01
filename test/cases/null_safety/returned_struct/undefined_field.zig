const Word = struct { text: []const u8, start: usize, end: usize };

fn find(text: []const u8, start: usize) ?Word {
    if (text.len <= start) return null;
    return .{ .text = text, .start = start, .end = undefined };
}

pub fn main() u8 {
    const word = find("one", 1) orelse return 0;
    return @truncate(word.start + word.end);
}
