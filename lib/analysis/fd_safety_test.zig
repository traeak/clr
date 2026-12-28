const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;
const tag = @import("../tag.zig");
const Gid = Refinements.Gid;
const fd_safety_mod = @import("fd_safety.zig");
const FdSafety = fd_safety_mod.FdSafety;

var test_buf: [4096]u8 = undefined;
var test_discarding = std.Io.Writer.Discarding.init(&test_buf);

fn initTest() struct { Context, Refinements } {
    const allocator = std.testing.allocator;
    FdSafety.initModule(allocator) catch unreachable;
    var ctx = Context.init(allocator, &test_discarding.writer);
    ctx.meta.file = "test.zig";
    ctx.push_fn("test_func") catch unreachable;
    ctx.setLocation(1, 1) catch unreachable;
    return .{ ctx, Refinements.init(allocator) };
}

fn testState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
        .restrict = .fd_safety,
    };
}

test "ret_safe does not modify fd_safety state (connectivity tracking handles leaks)" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create a scalar with fd_safety.open state
    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = fd_gid;

    const state = testState(&ctx, &results, &refinements);

    // ret_safe should NOT modify fd_safety - connectivity tracking handles leak detection
    try Inst.apply(state, 1, .{ .ret_safe = .{ .src = .{ .inst = 0 } } });

    // Check the fd state is unchanged (still open, not closed)
    const fd_ref = refinements.at(fd_gid);
    const fd_safety = fd_ref.scalar.analyte.fd_safety.?;
    try std.testing.expect(fd_safety.getForTest().closed == null);
}

test "call intercepts posix.open and sets fd_safety.open state" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});

    const state = testState(&ctx, &results, &refinements);

    ctx.meta.file = "std/fs/Dir.zig";
    try ctx.push_fn("fs.Dir.openFileZ");
    try ctx.setLocation(904, 32);

    // Call posix.open - Inst.call creates the return structure
    const scalar_type: tag.Type = .{ .scalar = .{} };
    const return_type: tag.Type = .{ .errorunion = .{ .to = &scalar_type } };
    try Inst.call(state, 0, null, return_type, &.{}, "std.posix.open");

    // Check the scalar (fd_t) has fd_safety.open state
    const eu_gid = results[0].refinement.?;
    const scalar_gid = refinements.at(eu_gid).errorunion.to;
    const fd_safety = refinements.at(scalar_gid).scalar.analyte.fd_safety.?;
    const opened = fd_safety.getForTest().opened;
    try std.testing.expect(opened.fd_type == .file);
    try std.testing.expectEqualStrings("fs.Dir.openFileZ", opened.trace.at(0).?.data.function);
    try std.testing.expectEqualStrings("std/fs/Dir.zig", opened.trace.at(0).?.data.file);
    try std.testing.expectEqual(@as(u32, 904), opened.trace.at(0).?.data.line);
    try std.testing.expectEqualStrings("test_func", opened.trace.at(1).?.data.function);
    try std.testing.expectEqualStrings("test.zig", opened.trace.at(1).?.data.file);
}

test "call intercepts posix.close and marks fd as closed" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create fd with open state
    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = fd_gid;

    const state = testState(&ctx, &results, &refinements);

    // Call posix.close with fd as arg
    const args = &[_]tag.Src{.{ .inst = 0 }};
    try Inst.call(state, 1, null, .{ .void = {} }, args, "std.posix.close");

    // Check the fd is marked as closed (open.closed is not null)
    const fd_safety = refinements.at(fd_gid).scalar.analyte.fd_safety.?;
    try std.testing.expect(fd_safety.getForTest().closed != null);
}

test "call intercepts posix.socket and sets socket fd_type" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});

    const state = testState(&ctx, &results, &refinements);

    // Call posix.socket - Inst.call creates the return structure
    const scalar_type: tag.Type = .{ .scalar = .{} };
    const return_type: tag.Type = .{ .errorunion = .{ .to = &scalar_type } };
    try Inst.call(state, 0, null, return_type, &.{}, "std.posix.socket");

    // Check the fd has socket type
    const eu_gid = results[0].refinement.?;
    const scalar_gid = refinements.at(eu_gid).errorunion.to;
    const fd_safety = refinements.at(scalar_gid).scalar.analyte.fd_safety.?;
    try std.testing.expect(fd_safety.getForTest().opened.fd_type == .socket);
}

test "aggregate_init incorporates fd_safety state from source elements" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    // Create source scalars - one with fd_safety set
    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });
    const other_gid = try refinements.appendEntity(.{ .scalar = .{} });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = fd_gid;
    results[1].refinement = other_gid;

    const state = testState(&ctx, &results, &refinements);

    // Create struct with the fd and other scalar
    const struct_type = tag.Type{ .@"struct" = &.{
        .type_id = 100,
        .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
    } };
    const elements = &[_]tag.Src{ .{ .inst = 0 }, .{ .inst = 1 } };
    try Inst.apply(state, 2, .{ .aggregate_init = .{ .ty = struct_type, .elements = elements } });

    // Check the struct's first field has fd_safety
    const struct_gid = results[2].refinement.?;
    const struct_ref = refinements.at(struct_gid);
    const field0_gid = struct_ref.@"struct".fields[0];
    const field0_fd = refinements.at(field0_gid).scalar.analyte.fd_safety;
    try std.testing.expect(field0_fd != null);
    try std.testing.expect(field0_fd.?.ref == refinements.at(fd_gid).scalar.analyte.fd_safety.?.ref);
}

test "close through copied fd handle closes original safety state" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_handle = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file });
    const original_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = fd_handle },
    } });
    const copied_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = fd_handle },
    } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = original_gid;
    results[1].refinement = copied_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 2, null, .{ .void = {} }, &.{.{ .inst = 1 }}, "std.posix.close");

    const original_fd = refinements.at(original_gid).scalar.analyte.fd_safety.?;
    try std.testing.expect(original_fd.getForTest().closed != null);
}

test "close in cloned branch does not close parent fd state" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });

    var branch_refinements = try refinements.clone(ctx.allocator);
    defer branch_refinements.deinit();

    var branch_results: [2]Inst = @splat(.{});
    branch_results[0].refinement = fd_gid;
    const branch_state = testState(&ctx, &branch_results, &branch_refinements);
    try Inst.call(branch_state, 1, null, .{ .void = {} }, &.{.{ .inst = 0 }}, "std.posix.close");

    try std.testing.expect(branch_refinements.at(fd_gid).scalar.analyte.fd_safety.?.closed != null);
    try std.testing.expect(refinements.at(fd_gid).scalar.analyte.fd_safety.?.closed == null);
}

test "mathematical operation on fd scalar reports error" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });
    const rhs_gid = try refinements.appendEntity(.{ .scalar = .{} });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = fd_gid;
    results[1].refinement = rhs_gid;

    const state = testState(&ctx, &results, &refinements);
    try std.testing.expectError(error.FdMath, Inst.apply(state, 2, .{ .add = .{
        .lhs = .{ .inst = 0 },
        .rhs = .{ .inst = 1 },
    } }));
}

test "onFinish descopes local fd copy without leaking while arg remains live" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_handle = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file });
    const arg_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = fd_handle },
    } });
    const local_copy_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = fd_handle },
    } });
    const return_gid = try refinements.appendEntity(.{ .void = {} });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = arg_gid;
    results[0].inst_tag = .{ .arg = .{ .value = arg_gid, .name_id = 0 } };
    results[1].refinement = local_copy_gid;

    try FdSafety.onFinish(&results, &ctx, &refinements, return_gid, false);

    try std.testing.expect(!refinements.at(arg_gid).scalar.analyte.fd_safety.?.descoped);
    try std.testing.expect(refinements.at(local_copy_gid).scalar.analyte.fd_safety.?.descoped);
}

test "onFinish reports local fd leak after all refinements descope" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });
    const return_gid = try refinements.appendEntity(.{ .void = {} });

    var results: [1]Inst = @splat(.{});
    results[0].refinement = fd_gid;

    try std.testing.expectError(error.FdLeak, FdSafety.onFinish(&results, &ctx, &refinements, return_gid, false));
    try std.testing.expect(refinements.at(fd_gid).scalar.analyte.fd_safety.?.descoped);
}

test "finalizeModule reports open tracked fd" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    _ = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });

    try std.testing.expectError(error.FdLeak, FdSafety.finalizeModule(&ctx, &refinements));
}

test "finalizeModule accepts closed tracked fd" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const fd_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .fd_safety = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .file }) },
    } });

    var results: [2]Inst = @splat(.{});
    results[0].refinement = fd_gid;

    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 1, null, .{ .void = {} }, &.{.{ .inst = 0 }}, "std.posix.close");

    try FdSafety.finalizeModule(&ctx, &refinements);
}

test "finalizeModule ignores stdio tracked fd" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    _ = try FdSafety.createForTest(.{ .trace = ctx.captureTrace(), .fd_type = .stdio });

    try FdSafety.finalizeModule(&ctx, &refinements);
}

// =============================================================================
// Names and result shapes of the 0.17.1 standard library
// =============================================================================

const scalar_ty: tag.Type = .{ .scalar = .{} };
/// Io.File is a handle and its flags
const io_file_ty: tag.Type = .{ .@"struct" = &.{ .type_id = 1, .fields = &.{ .{ .scalar = .{} }, .{ .@"struct" = &.{ .type_id = 2, .fields = &.{.{ .scalar = .{} }} } } } } };
/// Io.net.Stream is a socket, which is a handle and its address
const io_stream_ty: tag.Type = .{ .@"struct" = &.{ .type_id = 3, .fields = &.{.{ .@"struct" = &.{ .type_id = 4, .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } } } }} } };

test "opening an Io.File tracks its handle until it is closed" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    for ([_][]const u8{ "Io.Dir.openFile", "Io.Dir.createFile" }) |open_fqn| {
        var results: [4]Inst = @splat(.{});
        const state = testState(&ctx, &results, &refinements);
        try Inst.call(state, 0, null, .{ .errorunion = .{ .to = &io_file_ty } }, &.{.{ .interned = .{ .ip_idx = 9999, .ty = io_file_ty } }}, open_fqn);

        const file_gid = refinements.at(results[0].refinement.?).errorunion.to;
        const handle_gid = refinements.at(file_gid).@"struct".fields[0];
        const opened = refinements.at(handle_gid).scalar.analyte.fd_safety.?.getForTest();
        try std.testing.expectEqual(.file, opened.opened.fd_type);
        try std.testing.expect(opened.closed == null);

        results[1].refinement = file_gid;
        try Inst.call(state, 2, null, .{ .void = {} }, &.{.{ .inst = 1 }}, "Io.File.close");
        try std.testing.expect(refinements.at(handle_gid).scalar.analyte.fd_safety.?.getForTest().closed != null);
        try std.testing.expectError(error.DoubleClose, Inst.call(state, 3, null, .{ .void = {} }, &.{.{ .inst = 1 }}, "Io.File.close"));
    }
}

test "closing an Io.net.Stream through a pointer closes the handle of its socket" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 0, null, .{ .errorunion = .{ .to = &io_stream_ty } }, &.{}, "Io.net.IpAddress.connect");

    const stream_gid = refinements.at(results[0].refinement.?).errorunion.to;
    const socket_gid = refinements.at(stream_gid).@"struct".fields[0];
    const handle_gid = refinements.at(socket_gid).@"struct".fields[0];
    try std.testing.expectEqual(.socket, refinements.at(handle_gid).scalar.analyte.fd_safety.?.getForTest().opened.fd_type);

    results[1].refinement = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = stream_gid } } });
    try Inst.call(state, 2, null, .{ .void = {} }, &.{.{ .inst = 1 }}, "Io.net.Stream.close");
    try std.testing.expect(refinements.at(handle_gid).scalar.analyte.fd_safety.?.getForTest().closed != null);
    try std.testing.expectError(error.UseAfterClose, Inst.call(state, 3, null, scalar_ty, &.{.{ .inst = 1 }}, "Io.net.Stream.shutdown"));
}

test "a syscall that opens a descriptor returns it directly" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    const cases = [_]struct { []const u8, fd_safety_mod.FdType }{
        .{ "os.linux.epoll_create1", .epoll },
        .{ "os.linux.dup", .dup },
        .{ "os.linux.socket", .socket },
        .{ "os.linux.openat", .file },
        .{ "(extern)dup", .dup },
        .{ "(extern)epoll_create1", .epoll },
    };
    for (cases) |case| {
        const fqn, const fd_type = case;
        var results: [5]Inst = @splat(.{});
        const state = testState(&ctx, &results, &refinements);
        try Inst.call(state, 0, null, scalar_ty, &.{}, fqn);
        const opened = refinements.at(results[0].refinement.?).scalar.analyte.fd_safety.?.getForTest().opened;
        try std.testing.expectEqual(fd_type, opened.fd_type);

        // Looking for an error isn't arithmetic on the descriptor, and gives a value that isn't one
        try Inst.call(state, 1, shouldNotRun, scalar_ty, &.{.{ .inst = 0 }}, "os.linux.errno");
        try std.testing.expect(refinements.at(results[1].refinement.?).scalar.analyte.fd_safety == null);

        const close_fqn = if (fqn[0] == '(') "(extern)close" else "os.linux.close";
        try Inst.call(state, 2, null, scalar_ty, &.{.{ .inst = 0 }}, close_fqn);
        try std.testing.expectError(error.UseAfterClose, Inst.call(state, 3, null, scalar_ty, &.{.{ .inst = 0 }}, "os.linux.write"));
        try std.testing.expectError(error.DoubleClose, Inst.call(state, 4, null, scalar_ty, &.{.{ .inst = 0 }}, close_fqn));
    }
}

test "a descriptor stays tracked when it is cast" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try Inst.call(state, 0, null, scalar_ty, &.{}, "os.linux.dup");
    try Inst.apply(state, 1, .{ .intcast = .{ .src = .{ .inst = 0 } } });
    try Inst.call(state, 2, null, scalar_ty, &.{.{ .inst = 1 }}, "os.linux.close");
    try std.testing.expect(refinements.at(results[0].refinement.?).scalar.analyte.fd_safety.?.getForTest().closed != null);
    try std.testing.expectError(error.DoubleClose, Inst.call(state, 3, null, scalar_ty, &.{.{ .inst = 1 }}, "os.linux.close"));
}

test "functions whose name only starts like a descriptor function are not intercepted" {
    var ctx, var refinements = initTest();
    defer FdSafety.deinitModule();
    defer ctx.deinit();
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    for ([_][]const u8{ "Io.File.closeMany", "Io.Dir.openFileAbsolute", "os.linux.close_range", "posix.reader", "app.posix.close", "my.Io.File.close" }) |fqn| {
        try std.testing.expect(!try FdSafety.call(state, 0, .{ .void = {} }, &.{}, fqn));
    }
}

fn shouldNotRun(_: *anyopaque, _: *anyopaque, _: Gid, _: []const Gid) anyerror!Gid {
    return error.ShouldNotRun;
}
