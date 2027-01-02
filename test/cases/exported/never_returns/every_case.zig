extern fn stop(code: c_int) noreturn;

fn fail(e: error{ First, Second }) noreturn {
    switch (e) {
        error.First => stop(1),
        error.Second => stop(2),
    }
}

fn check(number: u32) error{ First, Second }!void {
    if (number == 7) return error.First;
    if (number == 9) return error.Second;
}

export fn run(number: u32) void {
    check(number) catch |e| fail(e);
}
