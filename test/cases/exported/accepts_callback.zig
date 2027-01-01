const Callback = *const fn (i32) callconv(.c) i32;
export fn apply(callback: Callback, x: i32) i32 {
    return callback(x);
}
export fn applyOptional(callback: ?Callback, x: i32) i32 {
    return if (callback) |c| c(x) else 0;
}
