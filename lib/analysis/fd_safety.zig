const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Analyte = @import("../Analyte.zig");
const Gid = Refinements.Gid;
const core = @import("../core.zig");
const tag = @import("../tag.zig");
const gates = @import("gates.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;

// strategy:
// FdSafety effectively tracks a list of file descriptor create points.
// Each analyte holds a reference to an index into this list.  Only
// "scalar" refinements may have an FdSafety analyte.  If an fd is reinterpreted
// as any other datatype it should trigger a failure.
//
// safety:
// prevent double-close.
// prevent use-after-close.
//
// leaks:
// when a refinement with a file descriptor goes out of scope, we check to see if
// it's closed.  If it's not closed and no other refinements in the table hold on
// to the same reference, then we trigger a leak warning.
//
// aliasing:  not implemented yet.

pub const FdType = enum {
    file, // open/openat, Io.File, Io.Dir
    socket, // socket/accept, Io.net
    pipe, // not tracked yet, see call
    epoll, // epoll_create/epoll_create1
    dup, // dup/dup2/dup3
    // note: leakage of stdio is tolerated.
    stdio, // any function that returns stdin or stdout.
};

pub const Open = struct {
    trace: Context.Trace,
    fd_type: FdType, // Type of fd (file, socket, pipe, etc.)
};

pub const Closed = struct {
    trace: Context.Trace,
};

pub const TrackedFd = struct {
    opened: Open,
    closed: ?Closed = null,
    // should be allowed to be specified as "false" in the future.
    final_leak_check: bool = true,
};

const FdRef = usize;
var tracked: std.ArrayListUnmanaged(TrackedFd) = .empty;
var list_allocator: std.mem.Allocator = undefined;
var initialized = false;

pub const FdSafety = struct {
    ref: FdRef,
    descoped: bool = false,
    closed: ?Closed = null,

    pub fn initModule(allocator: std.mem.Allocator) !void {
        list_allocator = allocator;
        if (initialized) {
            tracked.clearRetainingCapacity();
        } else {
            tracked = .empty;
            initialized = true;
        }
    }

    pub fn deinitModule() void {
        if (!initialized) return;
        tracked.deinit(list_allocator);
        tracked = .empty;
        initialized = false;
    }

    pub fn finalizeModule(ctx: *Context, refinements: *Refinements) !void {
        if (!initialized) return;
        for (tracked.items, 0..) |fd, ref| {
            if (!fd.final_leak_check) continue;
            if (fd.opened.fd_type == .stdio) continue;
            if (hasOpenFdRef(refinements, ref)) return reportFdLeak(ctx, fd.opened);
        }
    }

    pub fn createForTest(open: Open) !FdSafety {
        return try createTracked(open);
    }

    pub fn getForTest(self: FdSafety) TrackedFd {
        var result = getTracked(self.ref).*;
        result.closed = self.closed;
        return result;
    }

    /// Trivial copy - no heap allocations to duplicate.
    pub fn copy(self: @This(), allocator: std.mem.Allocator) error{OutOfMemory}!@This() {
        _ = allocator;
        return self;
    }

    /// Hash this analysis state for memoization.
    pub fn hash(self: @This(), hasher: *std.hash.Wyhash) void {
        hasher.update(std.mem.asBytes(&self.ref));
        hasher.update(&.{@as(u8, if (self.descoped) 1 else 0)});
        hasher.update(&.{@as(u8, if (self.closed != null) 1 else 0)});
    }

    /// Runtime call filter for fd operations.
    /// Intercepts posix.open, posix.close, etc.
    pub fn call(
        state: State,
        index: usize,
        return_type: tag.Type,
        args: []const tag.Src,
        fqn: []const u8,
    ) anyerror!bool {
        _ = return_type;

        // The result is an integer that may be an error, so nothing that is calculated from it is a descriptor
        if (gates.isLinuxErrno(fqn)) return true;

        // Most std.Io functions are analyzed too, so this doesn't intercept them
        if (gates.isIoUse(fqn)) try checkFdUse(state, args);

        if (gates.isIoFileOpen(fqn)) {
            try handleFdOpen(state, index, .file, fqn);
            return true;
        }

        if (gates.isIoSocketOpen(fqn)) {
            try handleFdOpen(state, index, .socket, fqn);
            return true;
        }

        if (gates.isPosixOpen(fqn) or gates.isPosixOpenat(fqn)) {
            try handleFdOpen(state, index, .file, fqn);
            return true;
        }

        if (gates.isPosixSocket(fqn) or gates.isPosixAccept(fqn)) {
            try handleFdOpen(state, index, .socket, fqn);
            return true;
        }

        if (gates.isPosixEpollCreate(fqn)) {
            try handleFdOpen(state, index, .epoll, fqn);
            return true;
        }

        if (gates.isPosixDup(fqn)) {
            try handleFdOpen(state, index, .dup, fqn);
            return true;
        }

        // dup2 replaces the destination fd, which is its second argument.
        if (gates.isPosixDup2(fqn)) {
            try handleFdDup2(state, args);
            return true;
        }

        // Both ends of a pipe are in one array, which has a single refinement for all elements.
        // Tracking that would report the second close as a double close, so pipes aren't tracked.
        if (gates.isPosixPipe(fqn) or gates.isIoThreadedPipe(fqn)) return true;

        if (gates.isPosixClose(fqn) or gates.isIoClose(fqn)) {
            try handleFdClose(state, args);
            return true;
        }

        // posix.read/write/etc. use fd - check for use-after-close
        if (gates.isPosixRead(fqn) or gates.isPosixWrite(fqn) or
            gates.isPosixPread(fqn) or gates.isPosixPwrite(fqn))
        {
            try checkFdUse(state, args);
            // Intercept to avoid diving into stdlib syscall code
            return true;
        }

        // posix.flock uses fd for file locking - intercept to avoid syscall code
        if (gates.isPosixFlock(fqn)) {
            try checkFdUse(state, args);
            return true;
        }

        return false;
    }

    /// Handle calls that return a new descriptor: an error union, or a plain integer for syscalls.
    fn handleFdOpen(state: State, index: usize, fd_type: FdType, fqn: []const u8) !void {
        const result_gid = state.results[index].refinement orelse
            std.debug.panic("fd_safety.handleFdOpen: result instruction {d} has no refinement", .{index});
        const payload_gid = if (gates.isRawSyscall(fqn)) result_gid else state.refinements.at(result_gid).errorunion.to;

        const fd_gid = handleOf(state.refinements, payload_gid);
        state.refinements.at(fd_gid).scalar.analyte.fd_safety = try createTracked(.{
            .trace = state.ctx.captureTrace(),
            .fd_type = fd_type,
        });
    }

    /// The descriptor of an argument or result: a descriptor itself, or a std.Io type that has one.
    /// It comes first in all of them: File.handle, Dir.handle, Socket.handle, Stream.socket and
    /// Server.socket. Methods can take their receiver by pointer.
    pub fn handleOf(refinements: *Refinements, gid: Gid) Gid {
        return switch (refinements.at(gid).*) {
            .scalar => gid,
            .pointer => |p| handleOf(refinements, p.info.to),
            .@"struct" => |s| handleOf(refinements, s.fields[0]),
            else => |ref| std.debug.panic("fd_safety.handleOf: expected a descriptor, got {s}", .{@tagName(ref)}),
        };
    }

    /// The descriptor that a call gets as its first argument, or null if it is a constant.
    pub fn handleArg(state: State, args: []const tag.Src) ?Gid {
        // args[0] exists because every gate that leads here is for functions that take a descriptor
        const gid = switch (args[0]) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("fd_safety.handleArg: instruction {d} has no refinement", .{inst}),
            // A constant isn't tracked, unless it is the address of a global
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return null,
            .fnptr => std.debug.panic("fd_safety.handleArg: a descriptor can't be a function", .{}),
        };
        return handleOf(state.refinements, gid);
    }

    /// Handle dup2 calls. The new descriptor is the second argument, so fd state belongs
    /// on that rather than on the call result.
    fn handleFdDup2(state: State, args: []const tag.Src) !void {
        if (args.len < 2) return;

        const dst_idx: Gid = switch (args[1]) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("fd_safety.handleFdDup2: destination fd instruction {d} has no refinement", .{inst}),
            .interned, .fnptr => return,
        };

        const dst_ref = state.refinements.at(dst_idx);
        if (dst_ref.* != .scalar) return;

        if (dst_ref.scalar.analyte.fd_safety) |old_fd_safety| {
            if (old_fd_safety.closed == null) {
                markClosed(state.refinements, old_fd_safety.ref, .{ .trace = state.ctx.captureTrace() });
            }
        }

        dst_ref.scalar.analyte.fd_safety = try createTracked(.{
            .trace = state.ctx.captureTrace(),
            .fd_type = .dup,
        });
    }

    /// Checks for double-close and marks fd as closed.
    fn handleFdClose(state: State, args: []const tag.Src) !void {
        const fd_gid = handleArg(state, args) orelse return; // a constant isn't tracked
        // Descriptors that weren't opened in the program aren't tracked
        const fd_safety = state.refinements.at(fd_gid).scalar.analyte.fd_safety orelse return;
        if (fd_safety.closed) |prev_close| {
            return reportDoubleClose(state.ctx, getTracked(fd_safety.ref).opened, prev_close);
        }

        markClosed(state.refinements, fd_safety.ref, .{ .trace = state.ctx.captureTrace() });
    }

    /// Check fd arguments for use-after-close.
    fn checkFdUse(state: State, args: []const tag.Src) !void {
        const fd_gid = handleArg(state, args) orelse return; // a constant isn't tracked
        // Descriptors that weren't opened in the program aren't tracked
        const fd_safety = state.refinements.at(fd_gid).scalar.analyte.fd_safety orelse return;
        if (fd_safety.closed) |close_site| {
            return reportUseAfterClose(state.ctx, getTracked(fd_safety.ref).opened, close_site);
        }
    }

    /// Handle store - propagate fd_safety state from source to destination.
    /// This is critical for tracking FDs stored into struct fields.
    pub fn store(state: State, index: usize, params: tag.Store) !void {
        _ = index;
        const results = state.results;
        const refinements = state.refinements;

        // Get pointer GID based on ptr type
        const ptr_gid: ?Gid = switch (params.ptr) {
            .inst => |ptr| results[ptr].refinement orelse
                std.debug.panic("fd_safety.store: ptr instruction {d} has no refinement", .{ptr}),
            .interned => |interned| refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        if (ptr_gid == null) return;

        const ptr_ref = refinements.at(ptr_gid.?);
        if (ptr_ref.* != .pointer) return;
        const pointee_gid = ptr_ref.pointer.info.to;

        // Copy fd_safety from source to destination
        copyFdSafetyState(state, pointee_gid, params.src);
    }

    /// Handle ret_safe - with connectivity tracking, no action needed.
    /// FDs reachable from return value are automatically not detected as leaks.
    pub fn ret_safe(state: State, index: usize, params: tag.RetSafe) !void {
        _ = state;
        _ = index;
        _ = params;
    }

    /// Handle ret_load - with connectivity tracking, no action needed.
    /// FDs reachable from return value are automatically not detected as leaks.
    pub fn ret_load(state: State, index: usize, params: tag.RetLoad) !void {
        _ = state;
        _ = index;
        _ = params;
    }

    /// Mark fd as returned (ownership transferred to caller).
    /// Called after receiving a return value from a function call.
    /// With connectivity tracking, no action is needed - fd's reachable from
    /// the return value are automatically not detected as leaks by the caller.
    pub fn call_return(refinements: *Refinements, return_gid: Gid) void {
        _ = refinements;
        _ = return_gid;
    }

    /// End-of-function checks - detect fd leaks.
    pub fn onFinish(results: []Inst, ctx: *Context, refinements: *Refinements, return_gid: Gid, locals_are_stale: bool) !void {
        _ = locals_are_stale; // descriptors have no check at the return itself
        var returned_fds = std.AutoHashMap(FdRef, void).init(ctx.allocator);
        defer returned_fds.deinit();
        collectReachableFds(refinements, return_gid, &returned_fds);

        for (results) |inst| {
            const idx = inst.refinement orelse continue;
            if (idx == return_gid) continue;
            if (isArg(inst)) continue;
            markDescopedRecursive(refinements, idx);
        }

        var checked_fds = std.AutoHashMap(FdRef, void).init(ctx.allocator);
        defer checked_fds.deinit();

        for (results) |inst| {
            const idx = inst.refinement orelse continue;
            if (idx == return_gid) continue;
            if (isArg(inst)) continue;

            try checkFdLeakRecursive(refinements, idx, ctx, &returned_fds, &checked_fds);
        }
    }

    fn isArg(inst: Inst) bool {
        const inst_tag = inst.inst_tag orelse return false;
        return std.meta.activeTag(inst_tag) == .arg;
    }

    fn markDescopedRecursive(refinements: *Refinements, gid: Gid) void {
        if (gid >= refinements.list.items.len) return;

        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => |*s| {
                if (s.analyte.fd_safety) |*fd_safety| {
                    fd_safety.descoped = true;
                }
            },
            .errorunion => markDescopedRecursive(refinements, ref.errorunion.to),
            .optional => markDescopedRecursive(refinements, ref.optional.to),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    markDescopedRecursive(refinements, field_gid);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        markDescopedRecursive(refinements, field_gid);
                    }
                }
            },
            else => {},
        }
    }

    fn checkFdLeakRecursive(
        refinements: *Refinements,
        gid: Gid,
        ctx: *Context,
        returned_fds: *std.AutoHashMap(FdRef, void),
        checked_fds: *std.AutoHashMap(FdRef, void),
    ) !void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => {
                const fd_safety = ref.scalar.analyte.fd_safety orelse return;
                const fd = getTracked(fd_safety.ref);
                if (fd_safety.closed != null) return;
                if (returned_fds.contains(fd_safety.ref)) return;
                if (checked_fds.contains(fd_safety.ref)) return;
                try checked_fds.put(fd_safety.ref, {});
                if (hasLiveFdRef(refinements, fd_safety.ref)) return;

                return reportFdLeak(ctx, fd.opened);
            },
            .errorunion => try checkFdLeakRecursive(refinements, ref.errorunion.to, ctx, returned_fds, checked_fds),
            .optional => try checkFdLeakRecursive(refinements, ref.optional.to, ctx, returned_fds, checked_fds),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    try checkFdLeakRecursive(refinements, field_gid, ctx, returned_fds, checked_fds);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        try checkFdLeakRecursive(refinements, field_gid, ctx, returned_fds, checked_fds);
                    }
                }
            },
            else => {},
        }
    }

    fn hasLiveFdRef(refinements: *Refinements, target: FdRef) bool {
        for (refinements.list.items) |refinement| {
            switch (refinement) {
                .scalar => |s| {
                    const fd_safety = s.analyte.fd_safety orelse continue;
                    if (fd_safety.ref == target and !fd_safety.descoped) return true;
                },
                else => {},
            }
        }
        return false;
    }

    /// Recursively collect FD identities from a refinement tree.
    fn collectReachableFds(refinements: *Refinements, gid: Gid, fds: *std.AutoHashMap(FdRef, void)) void {
        var visited = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer visited.deinit();
        collectReachableFdsInner(refinements, gid, fds, &visited);
    }

    fn collectReachableFdsInner(
        refinements: *Refinements,
        gid: Gid,
        fds: *std.AutoHashMap(FdRef, void),
        visited: *std.AutoHashMap(Gid, void),
    ) void {
        if (gid >= refinements.list.items.len) return;
        if ((visited.getOrPut(gid) catch @panic("out of memory")).found_existing) return; // values can refer to each other

        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => {
                // Check for FD state
                if (ref.scalar.analyte.fd_safety) |fd| {
                    fds.put(fd.ref, {}) catch return;
                }
            },
            .pointer => |p| collectReachableFdsInner(refinements, p.info.to, fds, visited),
            .optional => |o| collectReachableFdsInner(refinements, o.to, fds, visited),
            .errorunion => |e| collectReachableFdsInner(refinements, e.to, fds, visited),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    collectReachableFdsInner(refinements, field_gid, fds, visited);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        collectReachableFdsInner(refinements, field_gid, fds, visited);
                    }
                }
            },
            else => {},
        }
    }

    // =========================================================================
    // Aggregate Init Handler
    // =========================================================================

    /// Handle aggregate_init - copy fd_safety state from source elements to struct fields.
    pub fn aggregate_init(state: State, index: usize, params: tag.AggregateInit) !void {
        const result_gid = state.results[index].refinement orelse
            std.debug.panic("fd_safety.aggregate_init: result instruction {d} has no refinement", .{index});
        const result_ref = state.refinements.at(result_gid);

        switch (result_ref.*) {
            .@"struct" => |s| {
                // For structs: copy fd_safety from each source element to corresponding field
                for (s.fields, 0..) |field_gid, i| {
                    if (i >= params.elements.len) break;
                    const src = params.elements[i];
                    copyFdSafetyState(state, field_gid, src);
                }
            },
            else => {},
        }
    }

    /// Copy fd_safety state from a source to a destination refinement.
    fn copyFdSafetyState(state: State, dst_gid: Gid, src: tag.Src) void {
        const src_gid: ?Gid = switch (src) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("fd_safety.copyFdSafetyState: source instruction {d} has no refinement", .{inst}),
            .interned => null, // Interned values don't have fd_safety
            .fnptr => null, // Function pointers don't have fd_safety
        };

        // For interned/fnptr sources, nothing to copy
        if (src_gid == null) return;

        const src_ref = state.refinements.at(src_gid.?);
        const dst_ref = state.refinements.at(dst_gid);

        // Copy fd_safety for scalar types
        switch (dst_ref.*) {
            .scalar => |*s| {
                if (src_ref.* != .scalar) return;
                const src_fd = src_ref.scalar.analyte.fd_safety orelse return;
                s.analyte.fd_safety = src_fd;
            },
            .@"struct" => |s| {
                // If destination is a struct, recurse into fields
                if (src_ref.* != .@"struct") return;
                const src_s = src_ref.@"struct";
                for (s.fields, 0..) |field_gid, i| {
                    if (i < src_s.fields.len) {
                        copyFdSafetyStateRecursive(state.refinements, field_gid, src_s.fields[i]);
                    }
                }
            },
            .optional => |o| {
                if (src_ref.* != .optional) return;
                copyFdSafetyStateRecursive(state.refinements, o.to, src_ref.optional.to);
            },
            .errorunion => |e| {
                if (src_ref.* != .errorunion) return;
                copyFdSafetyStateRecursive(state.refinements, e.to, src_ref.errorunion.to);
            },
            // Other types don't have fd_safety
            else => {},
        }
    }

    /// Recursively copy fd_safety state from source GID to destination GID.
    fn copyFdSafetyStateRecursive(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const src_ref = refinements.at(src_gid);
        const dst_ref = refinements.at(dst_gid);

        switch (dst_ref.*) {
            .scalar => |*s| {
                if (src_ref.* != .scalar) return;
                const src_fd = src_ref.scalar.analyte.fd_safety orelse return;
                s.analyte.fd_safety = src_fd;
            },
            .@"struct" => |s| {
                if (src_ref.* != .@"struct") return;
                const src_s = src_ref.@"struct";
                for (s.fields, 0..) |field_gid, i| {
                    if (i < src_s.fields.len) {
                        copyFdSafetyStateRecursive(refinements, field_gid, src_s.fields[i]);
                    }
                }
            },
            .optional => |o| {
                if (src_ref.* != .optional) return;
                copyFdSafetyStateRecursive(refinements, o.to, src_ref.optional.to);
            },
            .errorunion => |e| {
                if (src_ref.* != .errorunion) return;
                copyFdSafetyStateRecursive(refinements, e.to, src_ref.errorunion.to);
            },
            else => {},
        }
    }

    /// A descriptor that is cast to another type is still that descriptor. Syscalls return it as a usize.
    pub fn transfer_op(state: State, index: usize, params: tag.TransferOp) !void {
        const src_gid: Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement.?,
            .interned, .fnptr => return, // constants aren't tracked
        };
        const src_ref = state.refinements.at(src_gid);
        if (src_ref.* != .scalar) return; // only scalars can be descriptors
        state.refinements.at(state.results[index].refinement.?).scalar.analyte.fd_safety = src_ref.scalar.analyte.fd_safety;
    }

    pub fn bit_and(state: State, index: usize, params: tag.BinOp(.bit_and)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn bit_or(state: State, index: usize, params: tag.BinOp(.bit_or)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn xor(state: State, index: usize, params: tag.BinOp(.xor)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn min(state: State, index: usize, params: tag.BinOp(.min)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn max(state: State, index: usize, params: tag.BinOp(.max)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn add(state: State, index: usize, params: tag.BinOp(.add)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn sub(state: State, index: usize, params: tag.BinOp(.sub)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn mul(state: State, index: usize, params: tag.BinOp(.mul)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn div(state: State, index: usize, params: tag.BinOp(.div)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn mod(state: State, index: usize, params: tag.BinOp(.mod)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn rem(state: State, index: usize, params: tag.BinOp(.rem)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn shl(state: State, index: usize, params: tag.BinOp(.shl)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn shr(state: State, index: usize, params: tag.BinOp(.shr)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn add_with_overflow(state: State, index: usize, params: tag.OverflowOp(.add_with_overflow)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn sub_with_overflow(state: State, index: usize, params: tag.OverflowOp(.sub_with_overflow)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn mul_with_overflow(state: State, index: usize, params: tag.OverflowOp(.mul_with_overflow)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }
    pub fn shl_with_overflow(state: State, index: usize, params: tag.OverflowOp(.shl_with_overflow)) !void {
        try checkBinMath(state, index, params.lhs, params.rhs);
    }

    pub fn not(state: State, index: usize, params: tag.UnOp(.not)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn trunc(state: State, index: usize, params: tag.UnOp(.trunc)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn ctz(state: State, index: usize, params: tag.UnOp(.ctz)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn sqrt(state: State, index: usize, params: tag.UnOp(.sqrt)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn sin(state: State, index: usize, params: tag.UnOp(.sin)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn cos(state: State, index: usize, params: tag.UnOp(.cos)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn tan(state: State, index: usize, params: tag.UnOp(.tan)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn exp(state: State, index: usize, params: tag.UnOp(.exp)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn exp2(state: State, index: usize, params: tag.UnOp(.exp2)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn log(state: State, index: usize, params: tag.UnOp(.log)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn log2(state: State, index: usize, params: tag.UnOp(.log2)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn log10(state: State, index: usize, params: tag.UnOp(.log10)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn floor(state: State, index: usize, params: tag.UnOp(.floor)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn ceil(state: State, index: usize, params: tag.UnOp(.ceil)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn round(state: State, index: usize, params: tag.UnOp(.round)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn trunc_float(state: State, index: usize, params: tag.UnOp(.trunc_float)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn neg(state: State, index: usize, params: tag.UnOp(.neg)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn abs(state: State, index: usize, params: tag.UnOp(.abs)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn popcount(state: State, index: usize, params: tag.UnOp(.popcount)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn byte_swap(state: State, index: usize, params: tag.UnOp(.byte_swap)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn bit_reverse(state: State, index: usize, params: tag.UnOp(.bit_reverse)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn clz(state: State, index: usize, params: tag.UnOp(.clz)) !void {
        try checkUnaryMath(state, index, params.src);
    }
    pub fn reduce(state: State, index: usize, params: tag.Reduce) !void {
        try checkUnaryMath(state, index, params.src);
    }

    fn checkBinMath(state: State, index: usize, lhs: tag.Src, rhs: tag.Src) !void {
        try checkFdMathSrc(state, index, lhs);
        try checkFdMathSrc(state, index, rhs);
    }

    fn checkUnaryMath(state: State, index: usize, src: tag.Src) !void {
        try checkFdMathSrc(state, index, src);
    }

    fn checkFdMathSrc(state: State, index: usize, src: tag.Src) !void {
        _ = index;
        const gid: Gid = switch (src) {
            .inst => |inst| state.results[inst].refinement orelse return,
            .interned, .fnptr => return,
        };
        const ref = state.refinements.at(gid);
        if (ref.* != .scalar) return;
        if (ref.scalar.analyte.fd_safety == null) return;
        return reportFdMath(state.ctx);
    }

    // =========================================================================
    // Error Reporting
    // =========================================================================

    fn reportDoubleClose(ctx: *Context, fd_state: Open, prev_close: Closed) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "double close in ", .{});
        try Context.printTrace(prev_close.trace, ctx.writer, "previously closed in ", .{});
        try Context.printTrace(fd_state.trace, ctx.writer, "originally opened in ", .{});
        return error.DoubleClose;
    }

    fn reportUseAfterClose(ctx: *Context, fd_state: Open, close_site: Closed) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "use after close in ", .{});
        try Context.printTrace(close_site.trace, ctx.writer, "closed in ", .{});
        try Context.printTrace(fd_state.trace, ctx.writer, "opened in ", .{});
        return error.UseAfterClose;
    }

    fn reportFdLeak(ctx: *Context, fd_state: Open) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "fd leak in ", .{});
        try Context.printTrace(fd_state.trace, ctx.writer, "opened in ", .{});
        return error.FdLeak;
    }

    fn reportFdMath(ctx: *Context) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "fd used in mathematical operation in ", .{});
        return error.FdMath;
    }
};

fn createTracked(open: Open) !FdSafety {
    if (!initialized) @panic("FdSafety module not initialized");
    const ref = tracked.items.len;
    try tracked.append(list_allocator, .{ .opened = open });
    return .{ .ref = ref };
}

fn getTracked(ref: FdRef) *TrackedFd {
    return getTrackedOrNull(ref) orelse @panic("invalid fd_safety ref");
}

fn getTrackedOrNull(ref: FdRef) ?*TrackedFd {
    if (!initialized) return null;
    if (ref >= tracked.items.len) return null;
    return &tracked.items[ref];
}

fn markClosed(refinements: *Refinements, target_ref: FdRef, closed: Closed) void {
    for (refinements.list.items) |*refinement| {
        if (refinement.* != .scalar) continue;
        const safety = refinement.scalar.analyte.fd_safety orelse continue;
        if (safety.ref == target_ref) {
            refinement.scalar.analyte.fd_safety.?.closed = closed;
        }
    }
}

fn hasOpenFdRef(refinements: *Refinements, target_ref: FdRef) bool {
    for (refinements.list.items) |refinement| {
        if (refinement != .scalar) continue;
        const safety = refinement.scalar.analyte.fd_safety orelse continue;
        if (safety.ref == target_ref and safety.closed == null) return true;
    }
    return false;
}

const debug = core.debug_mode;

/// Validates that fd_safety is correctly set on refinements.
/// - ALLOWED: .scalar (file descriptors are integer values)
/// - MUST BE NULL: .pointer, .optional, .errorunion, .struct, .union, .recursive, .fnptr, .allocator
/// - NO ANALYTE: .void, .noreturn, .unimplemented
pub fn testValid(refinement: Refinements.Refinement, idx: usize) void {
    if (!debug) return;
    switch (refinement) {
        // ALLOWED - fd_safety can be null or non-null on scalars
        .scalar => {},
        // MUST BE NULL - fd_safety only applies to scalar file descriptors
        .pointer => |p| {
            if (p.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on pointer (idx={d})", .{idx});
        },
        .pointer_union => |p| {
            if (p.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on pointer union (idx={d})", .{idx});
        },
        .optional => |o| {
            if (o.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on optional (idx={d})", .{idx});
        },
        .errorunion => |e| {
            if (e.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on errorunion (idx={d})", .{idx});
        },
        .@"struct" => |st| {
            if (st.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on struct (idx={d})", .{idx});
        },
        .@"union" => |u| {
            if (u.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on union (idx={d})", .{idx});
        },
        .recursive => |rec| {
            if (rec.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on recursive (idx={d})", .{idx});
        },
        .fnptr => |f| {
            if (f.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on fnptr (idx={d})", .{idx});
        },
        .allocator => |a| {
            if (a.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on allocator (idx={d})", .{idx});
        },
        .hashmap => |h| {
            if (h.analyte.fd_safety != null) std.debug.panic("fd_safety must be null on hashmap (idx={d})", .{idx});
        },
        // NO ANALYTE - trivial types
        .void, .noreturn, .unimplemented => {},
    }
}
