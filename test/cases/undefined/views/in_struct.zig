const State = extern struct { a: i32, b: i32 };
const View = struct { words: [*]const i32, len: usize };

fn view(state: *const State) View {
    return .{ .words = @ptrCast(state), .len = 2 };
}

pub fn main() u8 {
    var i: usize = 1;
    _ = &i;
    var state: State = .{ .a = 1, .b = 2 };
    _ = &state;
    const all = view(&state);
    return if (i < all.len and all.words[i] == 2) 0 else 1;
}
