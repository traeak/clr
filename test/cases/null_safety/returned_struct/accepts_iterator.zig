const Words = struct {
    text: []const u8,
    at: usize = 0,

    const Word = struct { text: []const u8, start: usize };

    fn next(it: *Words) ?Word {
        const start = it.at;
        if (it.text.len <= start) return null;
        var end = start;
        while (end < it.text.len and it.text[end] != ' ') end += 1;
        it.at = end + 1;
        return .{ .text = it.text[start..end], .start = start };
    }
};

pub fn main() u8 {
    var words: Words = .{ .text = "one two three" };
    var total: usize = 0;
    while (words.next()) |word| total += word.text.len + word.start;
    return @truncate(total);
}
