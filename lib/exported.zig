//! Functions that C code can call. CLR doesn't see the caller, so it assumes what it passes, and what other calls
//! left in globals: everything is set, pointers refer to memory of their own, and optionals can be null.

const std = @import("std");
const core = @import("core.zig");
const tag = @import("tag.zig");
const Analyte = @import("Analyte.zig");
const Refinements = @import("Refinements.zig");
const Context = @import("Context.zig");
const State = @import("lib.zig").State;
const Refinement = Refinements.Refinement;
const Gid = Refinements.Gid;
const Type = core.Type;

/// How many values of a type can be in each other, e.g. the nodes of a list. It is enough to get from one to the
/// next and the one after it.
const max_nesting = 3;

/// Types that refer to many others would take too long to describe with all of them.
const max_entities = 4000;

/// Creates the values of one argument or global.
const Builder = struct {
    refinements: *Refinements,
    ctx: *Context,
    limit: usize,
    /// The types of the structs and unions that the current value is in
    path: std.ArrayListUnmanaged(u32) = .empty,
    /// Optionals that end a chain of values, because nothing more is described there. They are null.
    ends: std.ArrayListUnmanaged(Gid) = .empty,

    fn create(self: *Builder, ty: *const Type) Gid {
        return self.refinements.appendEntity(self.describe(ty)) catch @panic("out of memory");
    }

    fn describe(self: *Builder, ty: *const Type) Refinement {
        var result: Refinement = switch (ty.*) {
            .pointer => |p| .{ .pointer = .{ .info = .{ .to = self.create(p.to) } } },
            .optional => |o| .{ .optional = .{ .to = self.create(o.to) } },
            .errorunion => |e| .{ .errorunion = .{ .to = self.create(e.to) } },
            .@"struct" => |s| blk: {
                self.push(s.type_id);
                defer _ = self.path.pop();
                const fields = self.refinements.list.allocator.alloc(Gid, s.fields.len) catch @panic("out of memory");
                for (fields, s.fields) |*field, *field_type| field.* = self.create(field_type);
                break :blk .{ .@"struct" = .{ .fields = fields, .type_id = s.type_id } };
            },
            .array => |a| blk: {
                const fields = self.refinements.list.allocator.alloc(Gid, a.len) catch @panic("out of memory");
                for (fields) |*field| field.* = self.create(a.to);
                break :blk .{ .@"struct" = .{ .fields = fields, .type_id = 0, .is_array = true, .is_sample = a.is_sample } };
            },
            .@"union" => |u| blk: {
                self.push(u.type_id);
                defer _ = self.path.pop();
                // Any of them can be active, and none is known to be
                const fields = self.refinements.list.allocator.alloc(?Gid, u.variants.len) catch @panic("out of memory");
                for (fields, u.variants) |*field, *variant| field.* = self.create(variant);
                break :blk .{ .@"union" = .{ .fields = fields, .type_id = u.type_id } };
            },
            .recursive => |id| {
                const full = self.ctx.getType(id) orelse std.debug.panic("type {d} isn't described", .{id});
                // The value that contains this one ends here, see `endsIn`
                if (!self.canNest(id)) return .{ .recursive = .{ .to = 0 } };
                return self.describe(full);
            },
            // The type of a value, not of a constant
            .null, .undefined => unreachable,
            .scalar, .allocator, .hashmap, .fnptr, .void, .unimplemented => return tag.typeToRefinement(ty.*, self.refinements) catch @panic("out of memory"),
        };
        result.setMultiplicity(tag.typeMultiplicity(ty.*));
        if (ty.* == .optional and self.endsIn(result.optional.to)) {
            self.ends.append(self.ctx.allocator, @intCast(self.refinements.list.items.len)) catch @panic("out of memory"); // added next
        }
        return result;
    }

    fn push(self: *Builder, type_id: u32) void {
        self.path.append(self.ctx.allocator, type_id) catch @panic("out of memory");
    }

    fn canNest(self: *Builder, type_id: u32) bool {
        if (self.refinements.list.items.len > self.limit) return false;
        return std.mem.count(u32, self.path.items, &.{type_id}) < max_nesting;
    }

    /// Whether this is a pointer to something that isn't described
    fn endsIn(self: *Builder, gid: Gid) bool {
        return switch (self.refinements.at(gid).*) {
            .pointer => |p| self.refinements.at(p.info.to).* == .recursive,
            .recursive => true,
            else => false,
        };
    }
};

/// Create a value that C code made, such as an argument.
pub fn createValue(refinements: *Refinements, ctx: *Context, ty: *const Type) Gid {
    var builder: Builder = .{ .refinements = refinements, .ctx = ctx, .limit = refinements.list.items.len + max_entities };
    defer builder.path.deinit(ctx.allocator);
    defer builder.ends.deinit(ctx.allocator);
    const gid = builder.create(ty);
    tag.splatInitInterned(refinements, gid);
    tag.splatInitCallerValue(refinements, gid, ctx);
    const meta = ctx.exported.?; // only exported functions get such values
    for (builder.ends.items) |end| {
        tag.splatInitGlobalOptional(refinements, end, true, .{ .file = meta.file, .line = meta.line, .column = meta.column orelse 0 });
    }
    return gid;
}

/// Let a global have any value, because another function can have set it. `ty` is its type.
pub fn forgetGlobal(refinements: *Refinements, ctx: *Context, ip_idx: u32, ty: *const Type) void {
    const old_gid = refinements.at(refinements.getGlobal(ip_idx).?).pointer.info.to;
    replace(refinements, old_gid, createValue(refinements, ctx, ty));
    refinements.global_cutoff = @intCast(refinements.list.items.len); // what it refers to isn't a local variable
}

/// Give a value the state of another one of the same type, but keep the entities that it consists of. Constant
/// addresses, like `&slots[3]`, refer to them.
fn replace(refinements: *Refinements, old_gid: Gid, new_gid: Gid) void {
    const allocator = refinements.list.allocator;
    const old = refinements.at(old_gid);
    const new = refinements.at(new_gid).*;
    if (std.meta.activeTag(old.*) == std.meta.activeTag(new)) switch (new) {
        .optional => |o| {
            old.optional.checked_null = false;
            replace(refinements, old.optional.to, o.to);
            return replaceState(refinements, old_gid, new_gid);
        },
        .errorunion => |e| {
            replace(refinements, old.errorunion.to, e.to);
            return replaceState(refinements, old_gid, new_gid);
        },
        .@"struct" => |s| if (s.fields.len == old.@"struct".fields.len) {
            for (old.@"struct".fields, s.fields) |old_field, new_field| replace(refinements, old_field, new_field);
            return replaceState(refinements, old_gid, new_gid);
        },
        else => {},
    };
    // It has no parts with an address of their own, or wasn't described completely
    const copy_gid = refinements.valueCopy(new_gid) catch @panic("out of memory");
    const entity = refinements.at(old_gid); // the table can have moved
    Refinements.freeEntity(allocator, entity.*);
    entity.* = refinements.at(copy_gid).*;
    refinements.at(copy_gid).* = .void;
    switch (entity.*) {
        .void, .noreturn, .unimplemented => {},
        inline else => |*data| data.gid = old_gid,
    }
}

fn replaceState(refinements: *Refinements, old_gid: Gid, new_gid: Gid) void {
    const allocator = refinements.list.allocator;
    switch (refinements.at(old_gid).*) {
        inline .optional, .errorunion, .@"struct" => |*old, t| {
            old.analyte.deinit(allocator);
            old.analyte = @field(refinements.at(new_gid), @tagName(t)).analyte.copy(allocator) catch @panic("out of memory");
        },
        else => unreachable, // see replace
    }
}

/// The description of a value ends where its type repeats too often, see Builder. A function goes further than that, so
/// describe what comes next. Does nothing if the entity is described already.
pub fn describeNext(state: State, gid: Gid, type_id: u32) void {
    if (state.ctx.exported == null or state.refinements.at(gid).* != .recursive) return;
    const ty = state.ctx.getType(type_id) orelse std.debug.panic("type {d} isn't described", .{type_id});
    replace(state.refinements, gid, createValue(state.refinements, state.ctx, ty));
}

/// An opaque pointer from C code is cast to what it really refers to. From here on, its memory has that type.
pub fn describeOpaque(state: State, pointer_gid: Gid, ty: *const Type) void {
    if (state.ctx.exported == null) return; // nothing comes from C code
    switch (ty.*) {
        .scalar, .void, .recursive, .unimplemented => return, // doesn't say more
        else => {},
    }
    const pointer = switch (state.refinements.at(pointer_gid).*) {
        .pointer => |p| p,
        .optional => |o| switch (state.refinements.at(o.to).*) {
            .pointer => |p| p,
            else => return, // isn't a pointer
        },
        else => return, // isn't a pointer, or it isn't known which one
    };
    const target_gid = pointer.info.to;
    if (state.refinements.at(target_gid).* != .scalar or !tag.splatIsFromCaller(state.refinements, target_gid)) return;
    const new_gid = createValue(state.refinements, state.ctx, &.{ .pointer = .{ .to = ty } });
    replace(state.refinements, target_gid, state.refinements.at(new_gid).pointer.info.to);
}

/// Memory from C code can hold structs of several types after each other, in a block that was allocated at once. The
/// first cast says what the block is, see above. A pointer that is cast to a struct with other fields gets a target
/// of its own, because the fields of the first one don't fit.
pub fn describeOtherStruct(state: State, pointer_gid: Gid, ty: *const Type) void {
    if (state.ctx.exported == null) return; // nothing comes from C code
    const pointer = switch (state.refinements.at(pointer_gid).*) {
        .pointer => |p| p,
        else => return, // isn't a pointer, or it isn't known which one
    };
    const target = state.refinements.at(pointer.info.to).*;
    if (ty.* != .@"struct" or target != .@"struct" or target.@"struct".is_array) return;
    if (target.@"struct".type_id == ty.@"struct".type_id) return;
    if (!tag.splatIsFromCaller(state.refinements, pointer.info.to) or tag.hasStructureOf(state.refinements, pointer.info.to, ty.*)) return;
    const new_gid = createValue(state.refinements, state.ctx, &.{ .pointer = .{ .to = ty } });
    state.refinements.at(pointer_gid).pointer.info.to = state.refinements.at(new_gid).pointer.info.to;
}

/// An exported function calls C code. That is like the caller: it can write to what the arguments point to, and what
/// it returns is described like an argument. Returns false if the call isn't finished, because it returns nothing.
pub fn externCall(state: State, index: usize, return_type: Type, args: []const Gid) !bool {
    const refinements = state.refinements;
    for (args) |arg| {
        const pointer_gid = if (refinements.at(arg).* == .optional) refinements.at(arg).optional.to else arg;
        switch (refinements.at(pointer_gid).*) {
            .pointer => |p| tag.splatWrittenByC(refinements, p.info.to, state.ctx),
            .pointer_union => |p| for (p.members) |member| tag.splatWrittenByC(refinements, member.to, state.ctx),
            else => {}, // C code gets a copy
        }
    }
    if (return_type == .void) return false; // can also be a function that never returns
    state.results[index].refinement = createValue(refinements, state.ctx, &return_type);
    return true;
}

/// What the generated code knows about the whole program
pub const Program = struct {
    getName: *const fn (u32) []const u8,
    getFieldId: *const fn (u32, u32) ?u32,
    getType: *const fn (u32) ?*const Type,
    initGlobals: *const fn (std.mem.Allocator, *Context) Refinements,
    /// The globals that aren't constant
    variables: []const Variable,
    /// Checks the program from `main` on, if it has one. Exits if there is an error.
    main: ?*const fn () void,
};

pub const Variable = struct { ip_idx: u32, ty: Type };

pub const Function = struct {
    name: []const u8,
    file: []const u8,
    line: u32,
    run: core.FnInterpreter,
    return_type: Type,
    param_types: []const Type,
};

/// Check a function with any arguments and any values in globals. Exits if there is an error.
fn run(program: *const Program, function: *const Function) void {
    var gpa: core.DebugAllocator = .init;
    defer _ = gpa.deinit();
    var buffer: [4096]u8 = undefined;
    var file_writer = core.stdoutWriter(&buffer);
    const is_clean = runWith(program, function, gpa.allocator(), &file_writer.interface) catch |err| {
        std.debug.print("Error: {}\n", .{err});
        file_writer.interface.flush() catch {};
        std.process.exit(1);
    };
    file_writer.interface.flush() catch {};
    if (!is_clean) std.process.exit(possible_error_status);
}

/// How a process ends that only found possible errors
const possible_error_status = 2;

/// False if there are possible errors.
pub fn runWith(program: *const Program, function: *const Function, allocator: std.mem.Allocator, writer: *std.Io.Writer) !bool {
    try Analyte.initModules(allocator);
    defer Analyte.deinitModules();
    var ctx = Context.init(allocator, writer);
    defer ctx.deinit();
    ctx.getName = program.getName;
    ctx.getFieldId = program.getFieldId;
    ctx.getType = program.getType;
    ctx.exported = .{ .function = function.name, .file = function.file, .line = function.line };

    var refinements = program.initGlobals(allocator, &ctx);
    defer refinements.deinit();
    refinements.has_c_pointers = true;
    for (program.variables) |*variable| forgetGlobal(&refinements, &ctx, variable.ip_idx, &variable.ty);
    tag.splatForgetValues(&refinements);

    const return_gid = try refinements.appendEntity(try tag.typeToRefinement(function.return_type, &refinements));
    tag.splatInitEntrypointReturnSlot(&refinements, return_gid, &ctx);
    const args = try allocator.alloc(Gid, function.param_types.len);
    defer allocator.free(args);
    for (args, function.param_types) |*arg, *param_type| arg.* = createValue(&refinements, &ctx, param_type);

    _ = try function.run(&ctx, &refinements, return_gid, args);
    refinements.testValid(0);
    return ctx.possible_errors.count() == 0;
}

/// A function that takes longer is given up on, so that the others are still checked.
const max_seconds = 120;

const Outcome = enum { clean, has_possible_error, has_error, failed };

/// Check every function in a process of its own, because the analyzer exits after an error, and stops if there is
/// something that it doesn't support.
pub fn runAll(program: *const Program, functions: []const Function) noreturn {
    var counts: std.EnumArray(Outcome, usize) = .initFill(0);
    var is_clean = true;
    if (program.main != null) is_clean = check(program, null) == .clean;
    for (functions) |*function| {
        const outcome = check(program, function);
        counts.getPtr(outcome).* += 1;
        if (outcome != .clean) is_clean = false;
    }

    var buffer: [256]u8 = undefined;
    var file_writer = core.stdoutWriter(&buffer);
    const out = &file_writer.interface;
    out.print("{d} exported function{s}: {d} without errors", .{ functions.len, if (functions.len == 1) "" else "s", counts.get(.clean) }) catch {};
    if (counts.get(.has_possible_error) > 0) out.print(", {d} with only possible errors", .{counts.get(.has_possible_error)}) catch {};
    if (counts.get(.has_error) > 0) out.print(", {d} with an error", .{counts.get(.has_error)}) catch {};
    if (counts.get(.failed) > 0) out.print(", {d} that CLR can't check", .{counts.get(.failed)}) catch {};
    out.writeAll("\n") catch {};
    out.flush() catch {};
    std.process.exit(if (is_clean) 0 else 1);
}

/// Check a function, or the program from `main` on.
fn check(program: *const Program, function: ?*const Function) Outcome {
    const name = if (function) |f| f.name else "main";
    const linux = std.os.linux;
    const pid = linux.fork();
    switch (linux.errno(pid)) {
        .SUCCESS => {},
        else => |err| std.debug.panic("unable to start a process: {s}", .{@tagName(err)}),
    }
    if (pid == 0) {
        const limit: linux.itimerspec = .{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = .{ .sec = max_seconds, .nsec = 0 } };
        _ = linux.setitimer(0, &limit, null);
        if (function) |f| run(program, f) else program.main.?();
        std.process.exit(0);
    }
    var status: i32 = 0;
    while (true) switch (linux.errno(linux.waitpid(@intCast(pid), &status, 0))) {
        .SUCCESS => break,
        .INTR => {},
        else => |err| std.debug.panic("unable to wait for a process: {s}", .{@tagName(err)}),
    };
    const ended: u32 = @bitCast(status);
    if (linux.W.IFEXITED(ended)) return switch (linux.W.EXITSTATUS(ended)) {
        0 => .clean,
        possible_error_status => .has_possible_error,
        else => .has_error,
    };
    if (linux.W.TERMSIG(ended) == .ALRM) {
        std.debug.print("CLR can't check {s}: it takes longer than {d} seconds\n", .{ name, max_seconds });
    } else {
        std.debug.print("CLR can't check {s}: the analyzer stopped\n", .{name});
    }
    return .failed;
}
