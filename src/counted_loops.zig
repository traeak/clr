//! Finds loops that run a fixed number of times with a counter that starts at 0 and is raised by 1
//! at the end of every run: every `for` over an array or a constant range, and a `while` that is
//! written like that. The runtime runs such a loop exactly, and the counter then tells which array
//! element a run uses. Everything that isn't proven here is left out.

const std = @import("std");
const compiler = @import("compiler");
const Air = compiler.Air;
const Ref = Air.Inst.Ref;
const Tag = Air.Inst.Tag;
const Data = Air.Inst.Data;

/// Longer loops aren't run exactly. No array with more elements is tracked element by element. If a
/// loop covers a whole longer array, three runs stand for all, so it is found too.
pub const max_runs = 16;

pub const CountedLoop = struct {
    /// Set by `FillingLoops` in codegen.zig: the arguments that have to point to a whole variable
    args: []const u8 = "",
    loop: u32,
    /// Around the condition and the body. A break from it starts the next run.
    block: u32,
    /// Decides between another run (true) and the exit
    cond_br: u32,
    runs: Runs,
    /// Slices that have as many elements as the one that `runs` is about, also itself
    same_length: []const u32 = &.{},
};

pub const Runs = union(enum) {
    /// Can be more than `max_runs`
    constant: u64,
    /// As many as this slice has elements. Its length can still turn out to be unknown.
    slice: u32,
};

/// The value of an integer variable where it is loaded.
pub const Counter = union(enum) {
    /// The variable is only ever set to this value, before a loop that uses it
    constant: u64,
    /// The number of the current run of this loop, from 0
    run_of: u32,
};

pub const Result = struct {
    loops: std.ArrayListUnmanaged(CountedLoop) = .empty,
    /// By the index of the load instruction
    counters: std.AutoHashMapUnmanaged(u32, Counter) = .empty,
    /// Loops with at least one run that set whole arrays, see `FillingLoops` in codegen.zig
    filling: []const CountedLoop = &.{},

    pub fn counterOf(self: *const Result, tags: []const Tag, data: []const Data, index_ref: Ref) ?Counter {
        if (self.counters.count() == 0) return null;
        return self.counters.get(strip(tags, data, index_ref) orelse return null);
    }

    pub fn byLoop(self: *const Result, loop: u32) ?CountedLoop {
        for (self.loops.items) |counted| if (counted.loop == loop) return counted;
        return null;
    }

    pub fn byCondBr(self: *const Result, cond_br: u32) ?CountedLoop {
        for (self.loops.items) |counted| if (counted.cond_br == cond_br) return counted;
        return null;
    }
};

/// A body on the way to the current instruction, and the position of the next one in it.
const Frame = struct {
    body: []const u32,
    position: usize,
    is_loop_body: bool,
};

/// `constants.get(ref)` returns the value of an integer constant.
pub fn find(arena: std.mem.Allocator, constants: anytype, tags: []const Tag, data: []const Data, extra: []const u32) Result {
    const body_start = extra[0];
    var finder: Finder(@TypeOf(constants)) = .{
        .arena = arena,
        .constants = constants,
        .tags = tags,
        .data = data,
        .extra = extra,
    };
    finder.walk(extra[body_start + 1 ..][0..extra[body_start]], false);
    return finder.result;
}

fn Finder(comptime Constants: type) type {
    return struct {
        arena: std.mem.Allocator,
        constants: Constants,
        tags: []const Tag,
        data: []const Data,
        extra: []const u32,
        frames: std.ArrayListUnmanaged(Frame) = .empty,
        /// What `bodiesOf` returned
        bodies: std.AutoHashMapUnmanaged(u32, []const []const u32) = .empty,
        result: Result = .{},

        const Self = @This();

        fn walk(self: *Self, body: []const u32, is_loop_body: bool) void {
            self.frames.append(self.arena, .{ .body = body, .position = 0, .is_loop_body = is_loop_body }) catch @panic("out of memory");
            const depth = self.frames.items.len - 1;
            for (body, 0..) |inst, i| {
                self.frames.items[depth].position = i;
                if (self.tags[inst] == .loop) self.checkLoop(inst);
                if (self.tags[inst] == .alloc) self.checkConstant(inst, body[i + 1 ..]);
                const bodies = self.bodiesOf(inst);
                for (bodies) |inner| self.walk(inner, self.tags[inst] == .loop or self.tags[inst] == .loop_switch_br);
            }
            _ = self.frames.pop();
        }

        /// The bodies inside an instruction. Those of `try` and of a `switch` that can run again are left
        /// out, so nothing is proven about what is in them. A `cond_br` has two, a block or loop has one.
        fn bodiesOf(self: *Self, inst: u32) []const []const u32 {
            if (self.bodies.get(inst)) |known| return known;
            var found: std.ArrayListUnmanaged([]const u32) = .empty;
            switch (self.tags[inst]) {
                .block, .loop => self.addBody(&found, self.data[inst].ty_pl.payload + 1, self.extra[self.data[inst].ty_pl.payload]),
                .dbg_inline_block => self.addBody(&found, self.data[inst].ty_pl.payload + 2, self.extra[self.data[inst].ty_pl.payload + 1]),
                .cond_br => { // two lengths and the branch hints, then the bodies
                    const payload = self.data[inst].pl_op.payload;
                    self.addBody(&found, payload + 3, self.extra[payload]);
                    self.addBody(&found, payload + 3 + self.extra[payload], self.extra[payload + 1]);
                },
                .switch_br => { // the number of cases, the length of the else body, and ten branch hints per word
                    const payload = self.data[inst].pl_op.payload;
                    const cases_len = self.extra[payload];
                    var at = payload + 2 + (cases_len + 1 + 9) / 10;
                    for (0..cases_len) |_| { // three lengths, the values, and the two ends of each range
                        const values_len = self.extra[at] + 2 * self.extra[at + 1];
                        const body_len = self.extra[at + 2];
                        self.addBody(&found, at + 3 + values_len, body_len);
                        at += 3 + values_len + body_len;
                    }
                    self.addBody(&found, at, self.extra[payload + 1]);
                },
                else => {}, // has none, or they aren't looked into
            }
            self.bodies.put(self.arena, inst, found.items) catch @panic("out of memory");
            return found.items;
        }

        fn addBody(self: *Self, list: *std.ArrayListUnmanaged([]const u32), start: u32, len: u32) void {
            list.append(self.arena, self.extra[start..][0..len]) catch @panic("out of memory");
        }

        /// A variable that is set once, right in the body that creates it, and used in a loop. This is
        /// what is left of a counter if the loop never starts a second run.
        fn checkConstant(self: *Self, variable: u32, rest: []const u32) void {
            const uses = self.usesOf(variable) orelse return;
            if (uses.second_store != null) return;
            const store = uses.first_store orelse return;
            const position = std.mem.indexOfScalar(u32, rest, store) orelse return;
            const value = self.constants.get(self.data[store].bin_op.rhs) orelse return;
            for (uses.loads.items) |load| {
                if (!self.isInLoop(rest[position + 1 ..], load)) continue;
                self.result.counters.put(self.arena, load, .{ .constant = value }) catch @panic("out of memory");
            }
        }

        fn checkLoop(self: *Self, loop: u32) void {
            const body = self.bodiesOf(loop)[0];
            if (body.len == 0 or !self.isRepeat(body[body.len - 1], loop) or self.countTargets(.repeat, loop) != 1) return;

            // The check whether there is another run: a block that ends with `if (counter < runs)`
            for (body, 0..) |block, block_position| {
                if (self.tags[block] != .block) continue;
                const block_body = self.bodiesOf(block)[0];
                if (block_body.len == 0) continue;
                const cond_br = block_body[block_body.len - 1];
                if (self.tags[cond_br] != .cond_br) continue;
                const condition = (self.data[cond_br].pl_op.operand.toIndex() orelse continue);
                if (self.tags[@intFromEnum(condition)] != .cmp_lt) continue;
                const compared = self.data[@intFromEnum(condition)].bin_op;
                const runs: Runs = if (self.constants.get(compared.rhs)) |constant| blk: {
                    if (constant == 0) return;
                    break :blk .{ .constant = constant };
                } else .{ .slice = self.measuredSlice(compared.rhs, body) orelse return };
                const variable = self.loadedVariable(compared.lhs, body) orelse return;
                const uses = self.usesOf(variable) orelse return;

                const branches = self.bodiesOf(cond_br);
                if (self.countTargetsIn(branches[1], .br, block) != 0) return; // the exit has to leave the loop
                const breaks = self.countTargets(.br, block);
                if (breaks == 0) return; // there is no second run

                // `for` raises the counter after the block. `while` does it at the end of the run.
                const first = uses.first_store orelse return;
                const second = uses.second_store orelse return;
                const start, const step = for ([2]u32{ first, second }, [2]u32{ second, first }) |step, start| {
                    if (self.endsWith(body[block_position + 1 ..], step)) break .{ start, step };
                    if (breaks == 1 and self.endsWith(branches[0], step) and
                        self.jumpsTo(branches[0][branches[0].len - 1], .br, block)) break .{ start, step };
                } else return;
                if (!self.isIncrement(self.data[step].bin_op.rhs, variable, body)) return;
                if (self.constants.get(self.data[start].bin_op.rhs) != 0 or !self.runsBeforeLoop(start)) return;

                self.result.loops.append(self.arena, .{ .loop = loop, .block = block, .cond_br = cond_br, .runs = runs, .same_length = self.sameLength(runs) }) catch @panic("out of memory");
                for (uses.loads.items) |load| {
                    // The step is the last thing a run does, so every load in the loop comes before it
                    if (!self.contains(body, load)) continue;
                    self.result.counters.put(self.arena, load, .{ .run_of = loop }) catch @panic("out of memory");
                }
                return;
            }
        }

        /// The slices that are proven to be as long as the one the loop is about. Before a `for` over
        /// several slices, Zig checks that: `if (a.len == b.len) {} else panic`.
        fn sameLength(self: *Self, runs: Runs) []const u32 {
            if (runs != .slice) return &.{};
            var slices: std.ArrayListUnmanaged(u32) = .empty;
            slices.append(self.arena, runs.slice) catch @panic("out of memory");
            var i: usize = 0;
            while (i < slices.items.len) : (i += 1) {
                // Only what comes before the loop, in the bodies around it, has run for sure
                for (self.frames.items) |frame| for (frame.body[0..frame.position]) |block| {
                    const pair = self.checkedLengths(block) orelse continue; // something else
                    const other = if (pair[0] == slices.items[i]) pair[1] else if (pair[1] == slices.items[i]) pair[0] else continue;
                    if (std.mem.indexOfScalar(u32, slices.items, other) != null) continue; // known already
                    slices.append(self.arena, other) catch @panic("out of memory");
                };
            }
            return slices.items;
        }

        /// The two slices whose lengths a safety check compares, if this is one.
        fn checkedLengths(self: *Self, block: u32) ?[2]u32 {
            if (self.tags[block] != .block) return null;
            const block_body = self.bodiesOf(block)[0];
            if (block_body.len != 1 or self.tags[block_body[0]] != .cond_br) return null;
            const failure = self.bodiesOf(block_body[0])[1];
            if (failure.len == 0 or self.tags[failure[failure.len - 1]] != .unreach) return null;
            if (self.countTargetsIn(failure, .br, block) != 0) return null;
            const condition: u32 = @intFromEnum(self.data[block_body[0]].pl_op.operand.toIndex() orelse return null);
            if (self.tags[condition] != .cmp_eq) return null;
            const compared = self.data[condition].bin_op;
            return .{ self.sliceOfLength(compared.lhs) orelse return null, self.sliceOfLength(compared.rhs) orelse return null };
        }

        fn sliceOfLength(self: *Self, ref: Ref) ?u32 {
            const length = strip(self.tags, self.data, ref) orelse return null;
            if (self.tags[length] != .slice_len) return null;
            return @intFromEnum(self.data[length].ty_op.operand.toIndex() orelse return null);
        }

        /// The slice whose length this is, if it is taken before the loop with this body.
        fn measuredSlice(self: *Self, ref: Ref, body: []const u32) ?u32 {
            const length = strip(self.tags, self.data, ref) orelse return null;
            if (self.tags[length] != .slice_len or self.contains(body, length)) return null;
            return @intFromEnum(self.data[length].ty_op.operand.toIndex() orelse return null);
        }

        const Uses = struct {
            first_store: ?u32 = null,
            second_store: ?u32 = null,
            loads: std.ArrayListUnmanaged(u32) = .empty,
        };

        /// Null if the variable is used for anything but loads and at most two stores, e.g. if its
        /// address is taken.
        fn usesOf(self: *Self, variable: u32) ?Uses {
            const ref = @as(Air.Inst.Index, @enumFromInt(variable)).toRef();
            if (isUsedInExtra(self.tags, self.data, self.extra, ref)) return null;
            var uses: Uses = .{};
            for (self.tags, self.data, 0..) |tag, *datum, i| {
                if (!isUsedInData(tag, datum, ref)) continue;
                const inst: u32 = @intCast(i);
                switch (tag) {
                    .load => uses.loads.append(self.arena, inst) catch @panic("out of memory"),
                    .store, .store_safe => {
                        if (datum.bin_op.lhs != ref or datum.bin_op.rhs == ref) return null;
                        if (uses.first_store == null) {
                            uses.first_store = inst;
                        } else if (uses.second_store == null) {
                            uses.second_store = inst;
                        } else return null;
                    },
                    .dbg_var_ptr => {},
                    else => return null,
                }
            }
            return uses;
        }

        /// The variable whose value this is, if it is loaded in `body`.
        fn loadedVariable(self: *Self, ref: Ref, body: []const u32) ?u32 {
            const load = strip(self.tags, self.data, ref) orelse return null;
            if (self.tags[load] != .load or !self.contains(body, load)) return null;
            const variable: u32 = @intFromEnum(self.data[load].ty_op.operand.toIndex() orelse return null);
            return if (self.tags[variable] == .alloc) variable else null;
        }

        /// Whether `inst` is in `rest`, and nothing but the jump at the end follows it.
        fn endsWith(self: *Self, rest: []const u32, inst: u32) bool {
            const position = std.mem.indexOfScalar(u32, rest, inst) orelse return false;
            for (rest[position + 1 ..], position + 2..) |next, end| switch (self.tags[next]) {
                .dbg_stmt, .dbg_empty_stmt => {},
                .br, .repeat => if (end != rest.len) return false,
                else => return false,
            };
            return true;
        }

        /// Whether this is `variable + 1`. With safety checks the sum is the value of a block:
        /// { x = add_with_overflow(variable, 1); if (overflow) panic else break x[0]; }
        fn isIncrement(self: *Self, ref: Ref, variable: u32, body: []const u32) bool {
            const inst: u32 = @intFromEnum(ref.toIndex() orelse return false);
            const sum: Air.Bin = switch (self.tags[inst]) {
                .add, .add_safe => .{ .lhs = self.data[inst].bin_op.lhs, .rhs = self.data[inst].bin_op.rhs },
                .block => blk: {
                    if (self.countTargets(.br, inst) != 1) return false;
                    const value = for (self.tags, self.data) |tag, datum| {
                        if (tag == .br and @intFromEnum(datum.br.block_inst) == inst) break datum.br.operand;
                    } else unreachable; // counted above
                    const field: u32 = @intFromEnum(value.toIndex() orelse return false);
                    if (self.tags[field] != .agg_field_val) return false;
                    const field_payload = self.data[field].ty_pl.payload;
                    if (self.extra[field_payload + 1] != 0) return false; // field 1 is the overflow bit
                    const operand: Ref = @enumFromInt(self.extra[field_payload]);
                    const add: u32 = @intFromEnum(operand.toIndex() orelse return false);
                    if (self.tags[add] != .add_with_overflow) return false;
                    const payload = self.data[add].ty_pl.payload;
                    break :blk .{ .lhs = @enumFromInt(self.extra[payload]), .rhs = @enumFromInt(self.extra[payload + 1]) };
                },
                else => return false,
            };
            return self.loadedVariable(sum.lhs, body) == variable and self.constants.get(sum.rhs) == 1;
        }

        /// Whether `store` runs every time before the loop that is being walked is entered.
        fn runsBeforeLoop(self: *Self, store: u32) bool {
            var i = self.frames.items.len;
            while (i > 0) {
                i -= 1;
                const frame = self.frames.items[i];
                if (std.mem.indexOfScalar(u32, frame.body[0..frame.position], store) != null) return true;
                if (frame.is_loop_body) return false; // set before an outer loop, so only once
            }
            return false;
        }

        /// Whether `wanted` is in a loop in `body`.
        fn isInLoop(self: *Self, body: []const u32, wanted: u32) bool {
            for (body) |inst| for (self.bodiesOf(inst)) |inner| {
                const found = if (self.tags[inst] == .loop) self.contains(inner, wanted) else self.isInLoop(inner, wanted);
                if (found) return true;
            };
            return false;
        }

        fn contains(self: *Self, body: []const u32, wanted: u32) bool {
            for (body) |inst| {
                if (inst == wanted) return true;
                for (self.bodiesOf(inst)) |inner| if (self.contains(inner, wanted)) return true;
            }
            return false;
        }

        fn isRepeat(self: *Self, inst: u32, loop: u32) bool {
            return self.tags[inst] == .repeat and @intFromEnum(self.data[inst].repeat.loop_inst) == loop;
        }

        const Jump = enum { br, repeat };

        fn jumpsTo(self: *Self, inst: u32, jump: Jump, target: u32) bool {
            return switch (jump) {
                .br => self.tags[inst] == .br and @intFromEnum(self.data[inst].br.block_inst) == target,
                .repeat => self.isRepeat(inst, target),
            };
        }

        fn countTargets(self: *Self, jump: Jump, target: u32) usize {
            var count: usize = 0;
            for (0..self.tags.len) |i| {
                if (self.jumpsTo(@intCast(i), jump, target)) count += 1;
            }
            return count;
        }

        fn countTargetsIn(self: *Self, body: []const u32, jump: Jump, target: u32) usize {
            var count: usize = 0;
            for (body) |inst| {
                if (self.jumpsTo(inst, jump, target)) count += 1;
                for (self.bodiesOf(inst)) |inner| count += self.countTargetsIn(inner, jump, target);
            }
            return count;
        }
    };
}

/// Whether `extra` contains a reference to an instruction. A number that only looks like it counts
/// too, which is safe. The names of variables are left out: what follows the zero at the end of a
/// name is memory that was never set, so the answer would differ from one compilation to the next.
pub fn isUsedInExtra(tags: []const Tag, data: []const Data, extra: []const u32, ref: Ref) bool {
    for (extra, 0..) |word, position| {
        if (word == @intFromEnum(ref) and !isInName(tags, data, extra, position)) return true;
    }
    return false;
}

fn isInName(tags: []const Tag, data: []const Data, extra: []const u32, position: usize) bool {
    for (tags, data) |tag, datum| switch (tag) {
        .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
            const start = datum.pl_op.payload;
            if (start > position) continue;
            // A name always ends with a zero
            const len = std.mem.indexOfScalar(u8, std.mem.sliceAsBytes(extra[start..]), 0).?;
            if (position <= start + len / 4) return true;
        },
        else => {},
    };
    return false;
}

/// Whether the data of an instruction, without its payload in `extra`, contains a reference to
/// another one. A number that only looks like it counts too, which is safe.
pub fn isUsedInData(tag: Tag, datum: *const Data, ref: Ref) bool {
    const words: *const [@sizeOf(Data) / 4]u32 = @ptrCast(@alignCast(datum));
    return std.mem.indexOfScalar(u32, words[0..operandWords(tag)], @intFromEnum(ref)) != null;
}

/// How many words of its data an instruction can use for operands. The others are never set for
/// some instructions, so they contain whatever was in memory before.
fn operandWords(tag: Tag) usize {
    return switch (tag) {
        // Nothing, a type, a position in the source or the loop to repeat
        .trap, .breakpoint, .unreach, .dbg_empty_stmt, .dbg_stmt, .ret_addr, .frame_addr => 0,
        .alloc, .ret_ptr, .c_va_start, .err_return_trace, .repeat => 0,
        // One operand
        .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10 => 1,
        .floor, .ceil, .round, .trunc_float, .neg, .neg_optimized => 1,
        .is_null, .is_non_null, .is_null_ptr, .is_non_null_ptr => 1,
        .is_err, .is_non_err, .is_err_ptr, .is_non_err_ptr => 1,
        .ret, .ret_safe, .ret_load, .set_err_return_trace, .c_va_end => 1,
        .is_named_enum_value, .tag_name, .error_name, .cmp_lte_errors_len => 1,
        // One operand and flags that don't fill the second word
        .atomic_load, .prefetch, .reduce, .reduce_optimized => 1,
        else => 2,
    };
}

/// The instruction that produces a value, without casts that keep it the same.
pub fn strip(tags: []const Tag, data: []const Data, ref: Ref) ?u32 {
    var inst: u32 = @intFromEnum(ref.toIndex() orelse return null);
    while (true) switch (tags[inst]) {
        // A cast to a smaller type isn't checked in every mode, but a counter is small
        .bit_cast, .bit_cast_safe, .int_cast, .int_cast_safe => inst = @intFromEnum(data[inst].ty_op.operand.toIndex() orelse return null),
        else => return inst,
    };
}
