// =============================================================================
// IMPORTANT: Tag handlers must NOT reach into analyte fields directly.
// Analyte manipulation (undefined, memory_safety) is the responsibility of
// analysis modules in lib/analysis/. Tag handlers should only:
//   1. Set up refinement STRUCTURE (pointer, scalar, struct, etc.)
//   2. Call splat() to dispatch to analysis modules
//   3. Use generic helpers like copyAnalyteState() that work on any analyte
// If you find yourself writing `.analyte.undefined_safety = ...` in a tag handler,
// that logic belongs in an analysis module instead.
// =============================================================================
//
// =============================================================================
// ENTITY OPERATION CLASSIFICATION
// =============================================================================
//
// Each tag performs one of these entity operations:
//
// CREATE - Allocate new independent entity
//   Tags: alloc, arg, bitcast (on value), bit_and, cmp_*,
//         ctz, sub, add_with_overflow, sub_with_overflow, is_non_err,
//         is_non_null, is_null, get_union_tag, unwrap_errunion_err,
//         wrap_errunion_err, wrap_errunion_payload, block, br, cond_br,
//         intcast, ptr_add, array_to_slice, slice, slice_len, aggregate_init
//
// CREATE-SEMIDEEP - Create new entity with value copy from source
//   (Copy values recursively, but pointers reference same target)
//   Tags: load, union_init, optional_payload, unwrap_errunion_payload,
//         struct_field_val
//
// CREATE-THAT-REFERENCES - Create new pointer entity referencing existing entity
//   Tags: struct_field_ptr, bitcast (on pointer), optional_payload_ptr (TODO),
//         unwrap_errunion_payload_ptr (TODO)
//
// MODIFY - Update pre-existing entity
//   Tags: store, ret_safe, ret_load, ret_ptr, set_union_tag,
//         memset_safe
//
// STDLIB OVERRIDE - Create structure for a known stdlib invariant pattern
//   Tags: hashmap_header
//
// NO-OP / METADATA - No entity impact
//   Tags: noop, noop_debug, dbg_stmt, dbg_var_ptr, dbg_var_val,
//         dbg_arg_inline, dbg_inline_block, unreach, ret_addr,
//         stack_trace_frames, @"try" (TODO)
//
// =============================================================================

const std = @import("std");
const Inst = @import("Inst.zig");
const Refinements = @import("Refinements.zig");
const Refinement = Refinements.Refinement;
const Context = @import("Context.zig");
const core = @import("core.zig");
const exported = @import("exported.zig");
const Gid = core.Gid;
const State = Inst.State;
const Analyte = @import("Analyte.zig");

// Re-export core types
pub const Meta = core.Meta;
pub const Name = core.Name;
pub const Type = core.Type;
pub const Src = core.Src;
pub const Interned = core.Interned;
pub const FnInterpreter = core.FnInterpreter;
pub const INVALID_GID = core.INVALID_GID;

/// State for initializing refinements via splatInit.
/// - defined: interned/global value, known to be defined
/// - undefined: interned/global value, known to be undefined
/// - runtime: stack/heap value, tag handler determines state
pub const InitState = enum { defined, undefined, runtime };

/// Convert a Type (from codegen) to a Refinement.
/// Used when storing interned values to determine the refinement structure.
/// Note: .null types are converted to .optional refinements since null is a valid defined value.
/// Note: For struct/union types, type_id is set to 0 here; actual type_id comes from tag struct fields.
///
/// ARCHITECTURE: This function creates ONLY the structural scaffolding of refinements.
/// All analyte fields (undefined_safety, memory_safety, null_safety, etc.) are left as null.
/// It is the responsibility of `splat` handlers in `lib/analysis/*.zig` to set analyte values.
/// This ensures a clean separation: tag.zig handles structure, analysis modules handle semantics.
///
/// SPECIAL EXCEPTION: `.undefined` carries AIR semantic information that would otherwise
/// be lost. In that one case, we still create structure here and then broadcast a dedicated
/// `splatInitUndefined` so analyses can mark the fresh refinement appropriately.
pub fn typeToRefinement(ty: Type, refinements: *Refinements) !Refinement {
    var result: Refinement = switch (ty) {
        .scalar => .{ .scalar = .{} },
        .void => .void,
        .pointer => |child| blk: {
            const child_ref = try typeToRefinement(child.to.*, refinements);
            const child_idx = try refinements.appendEntity(child_ref);
            break :blk .{ .pointer = .{ .info = .{ .to = child_idx, .empty = child.empty } } };
        },
        .optional => |child| blk: {
            const child_ref = try typeToRefinement(child.to.*, refinements);
            const child_idx = try refinements.appendEntity(child_ref);
            break :blk .{ .optional = .{ .to = child_idx } };
        },
        .errorunion => |child| blk: {
            const child_ref = try typeToRefinement(child.to.*, refinements);
            const child_idx = try refinements.appendEntity(child_ref);
            break :blk .{ .errorunion = .{ .to = child_idx } };
        },
        .null => |child| blk: {
            // .null always wraps the INNER type of an optional (e.g., *u8 for ?*u8)
            // We create an optional refinement around the inner type
            // Codegen ensures .null never wraps .optional directly
            const child_ref = try typeToRefinement(child.to.*, refinements);
            const child_idx = try refinements.appendEntity(child_ref);
            break :blk .{ .optional = .{ .to = child_idx } };
        },
        .undefined => |child| blk: {
            // .undefined wraps a type - recurse into the inner structural type, then
            // broadcast the dedicated undefined-init exception described above.
            // This handles per-field undefined for struct fields like .{ .x = 42, .y = undefined }.
            var inner_ref = try typeToRefinement(child.to.*, refinements);
            const empty_meta = Meta{ .file = "", .line = 0, .function = "" };
            splatInitUndefined(refinements, &inner_ref, empty_meta);
            break :blk inner_ref;
        },
        .allocator => |alloc_type| blk: {
            // Allocator refinement - type_id uniquely identifies allocator type
            break :blk .{ .allocator = .{ .type_id = alloc_type.type_id } };
        },
        .hashmap => |hashmap_type| blk: {
            const metadata_gid = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
            break :blk .{ .hashmap = .{
                .type_id = hashmap_type.type_id,
                .metadata_gid = metadata_gid,
                .entries = try refinements.list.allocator.alloc(Refinements.Refinement.HashMapRef.Entry, 0),
            } };
        },
        .@"struct" => |struct_type| blk: {
            const allocator = refinements.list.allocator;
            const fields = allocator.alloc(Gid, struct_type.fields.len) catch @panic("out of memory");
            for (struct_type.fields, 0..) |field_type, i| {
                fields[i] = try refinements.appendEntity(try typeToRefinement(field_type, refinements));
            }
            break :blk .{ .@"struct" = .{ .fields = fields, .type_id = struct_type.type_id } };
        },
        .array => |array_type| blk: {
            const fields = refinements.list.allocator.alloc(Gid, array_type.len) catch @panic("out of memory");
            for (fields) |*field| {
                field.* = try refinements.appendEntity(try typeToRefinement(array_type.to.*, refinements));
            }
            break :blk .{ .@"struct" = .{ .fields = fields, .type_id = 0, .is_array = true, .is_sample = array_type.is_sample } };
        },
        .@"union" => |union_type| blk: {
            const allocator = refinements.list.allocator;
            // Union variants start as inactive (null)
            const fields = allocator.alloc(?Gid, union_type.variants.len) catch @panic("out of memory");
            for (fields) |*f| {
                f.* = null;
            }
            break :blk .{ .@"union" = .{ .fields = fields, .type_id = union_type.type_id } };
        },
        .fnptr => blk: {
            // Function pointer type marker - choices come from Src.fnptr at store time
            break :blk .{ .fnptr = .{ .choices = &.{} } };
        },
        .recursive => blk: {
            // Recursive type reference - return a placeholder .recursive refinement.
            // The actual pointer tracking happens through runtime assignments
            // (e.g., node.next = &other_node), not through type descriptions.
            // Traversal functions skip .recursive to avoid infinite loops.
            break :blk .{ .recursive = .{ .to = 0 } };
        },
        .unimplemented => .unimplemented,
    };
    result.setMultiplicity(typeMultiplicity(ty));
    return result;
}

pub fn typeMultiplicity(ty: Type) core.Multiplicity {
    return switch (ty) {
        .scalar => |payload| payload.multiplicity,
        .pointer => |payload| payload.multiplicity,
        .optional => |payload| payload.multiplicity,
        .errorunion => |payload| payload.multiplicity,
        .null => |payload| payload.multiplicity,
        .undefined => |payload| typeMultiplicity(payload.to.*),
        .allocator => |payload| payload.multiplicity,
        .hashmap => |payload| payload.multiplicity,
        .fnptr => |payload| payload.multiplicity,
        .recursive => .single,
        .@"struct" => |payload| payload.multiplicity,
        .@"union" => |payload| payload.multiplicity,
        .array => .region,
        .void, .unimplemented => .single,
    };
}

// Tag payload types

/// Entity operation: CREATE
/// Creates pointer entity + pointee entity
pub const Alloc = struct {
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // ty is the type being allocated, wrap it in a pointer
        const pointee_ref = try typeToRefinement(self.ty, state.refinements);
        const pointee_gid = try state.refinements.appendEntity(pointee_ref);
        splatInit(state.refinements, pointee_gid, state.ctx, .runtime);
        const ptr_gid = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = pointee_gid } } });
        splatInit(state.refinements, ptr_gid, state.ctx, .runtime);
        try splat(.alloc, state, index, self);
    }
};

/// Entity operation: CREATE
/// Creates an .allocator refinement from a call to .allocator() method.
/// The type_id uniquely identifies the allocator type (e.g., GPA vs PageAllocator).
/// If arena_inst is set, this allocator comes from ArenaAllocator.allocator().
pub const MkAllocator = struct {
    type_id: u32, // Allocator type ID (FQN hash of .allocator() method)
    arena_inst: ?usize = null, // If from arena, the instruction index of the arena alloc

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get the arena's POINTEE GID if this is from an arena.
        // We follow the pointer to get the pointee GID so that shims
        // (which receive the loaded arena value) can use the same GID.
        const arena_gid: ?Refinements.Gid = if (self.arena_inst) |arena_idx| blk: {
            const arena_ptr_gid = state.results[arena_idx].refinement orelse break :blk null;
            // Follow pointer to get pointee GID
            const ptr_ref = state.refinements.at(arena_ptr_gid);
            if (ptr_ref.* != .pointer) break :blk null;
            break :blk ptr_ref.pointer.info.to;
        } else null;

        // Create an allocator refinement with the type_id and arena_gid
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{
            .allocator = .{ .type_id = self.type_id, .arena_gid = arena_gid },
        });

        try splat(.mkallocator, state, index, self);
    }
};

/// Entity operation: NONE
/// Marks an ArenaAllocator as deinited. All allocations made via this arena
/// are considered freed. Tracks arena_inst to identify which arena was deinited.
pub const ArenaDeinit = struct {
    arena_inst: ?usize, // Instruction index of the arena alloc

    pub fn apply(self: @This(), state: State, index: usize) !void {
        try splat(.arena_deinit, state, index, self);
    }
};

/// Entity operation: CREATE
/// Creates an ArenaAllocator struct. The child_allocator_inst tracks the runtime
/// allocator instance used to back the arena (null if comptime like page_allocator).
/// The handler checks if the child allocator is from a deinited arena.
pub const ArenaInit = struct {
    child_allocator_inst: ?usize, // Instruction index of child allocator (null if comptime)
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create the ArenaAllocator struct refinement from the type
        const ref = try typeToRefinement(self.ty, state.refinements);
        const gid = try state.refinements.appendEntity(ref);
        splatInit(state.refinements, gid, state.ctx, .runtime);
        state.results[index].refinement = gid;
        try splat(.arena_init, state, index, self);
    }
};

/// Entity operation: SHARE (global refinements) or CREATE (interned)
/// For runtime args: shares the caller's entity directly via global GID.
/// For compile-time args: creates entity in global refinements.
///
/// AIR Semantics:
/// - AIR arg instructions contain VALUES directly, not pointers to stack locations.
/// - If the parameter type is `*u8`, the instruction contains the pointer value.
/// - If the parameter type is `u8`, the instruction contains the scalar value.
/// - Taking `&param` in source code generates explicit `alloc` + `store` in AIR.
///
/// Global Refinements Architecture:
/// - With a single global refinements table, the caller's GID IS the callee's GID.
/// - No copying needed - callee directly references caller's entity.
/// - No backpropagation needed - modifications are direct to the shared entity.
///
/// Example for `fn set_value(ptr: *u8) { ptr.* = 5; }`:
/// - Caller passes pointer entity P1 -> scalar S1 (undefined) at some GID
/// - Arg stores that same GID in results[index].refinement
/// - store(ptr=0) follows P1 to S1, marks S1 as defined (direct modification)
pub const Arg = struct {
    name_id: u32, // Parameter name ID, resolved via ctx.getName()
    /// GID of the argument value from the caller's refinements.
    /// With unified args slice, caller passes Gids directly.
    value: Gid,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Direct GID assignment - caller already created the refinement
        state.results[index].refinement = self.value;
        // name_id is in inst_tag (stored by Inst.apply)
        try splat(.arg, state, index, self);
    }
};

/// Entity operation: CREATE (on value) or CREATE-THAT-REFERENCES (on pointer)
/// For pointers: creates new pointer entity referencing same pointee.
/// For values: creates new entity.
pub const Bitcast = struct {
    /// Source value being bitcast.
    src: Src,
    /// Destination type - available for analysis handlers.
    /// NOTE: Optional pointers (?*T) are the ONLY optional type with the same
    /// bit width as their non-optional form (null = address 0). This is why
    /// bitcast can convert *T to ?*T without changing the value.
    ty: Type,
    /// The destination type if it is an integer
    int: ?core.IntType = null,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        switch (self.src) {
            .inst => |src| {
                var src_gid = state.results[src].refinement orelse return;
                // A cast from an optional pointer to a pointer leaves no optional. Zig checks it like `.?`.
                if (self.ty == .pointer and state.refinements.at(src_gid).* == .optional) src_gid = state.refinements.at(src_gid).optional.to;
                if (self.ty == .pointer) exported.describeOpaque(state, src_gid, self.ty.pointer.to);
                if (self.ty == .pointer and !keepsElements(state.refinements, src_gid, self.ty.pointer.to.*)) {
                    collapsePointedToArrays(state.refinements, src_gid);
                }

                // The only structural exception is wrapping a pointer in an optional-pointer.
                // Otherwise bitcast is just a valueCopy that preserves the existing pointee shape.
                if (self.ty == .optional and state.refinements.at(src_gid).* == .pointer and self.ty.optional.to.* == .pointer) {
                    const copied_ptr_gid = try state.refinements.valueCopy(src_gid);
                    const opt_gid = try state.refinements.appendEntity(.{
                        .optional = .{ .to = copied_ptr_gid },
                    });
                    state.results[index].refinement = opt_gid;
                } else {
                    const copy_gid = try state.refinements.valueCopy(src_gid);
                    state.results[index].refinement = copy_gid;
                    if (self.ty == .pointer) exported.describeOtherStruct(state, copy_gid, self.ty.pointer.to);
                    if (self.ty == .pointer) for (pointerInfos(state.refinements, copy_gid)) |*info| {
                        switch (self.ty.pointer.to.*) {
                            .array => |array_type| info.len = partLength(state.refinements, info.*, array_type.len),
                            // A slice stays as long as it was
                            else => |to| if (typeMultiplicity(to) != .region) {
                                info.len = null;
                            } else if (holdsSeveral(state.refinements, info.to, to) and !Refinement.mayHaveMany(state.refinements, info.*)) {
                                info.raw_bytes = .cast;
                            },
                        }
                    };
                }
            },
            .interned => |interned| {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                    state.results[index].refinement = global_gid;
                } else {
                    // Not tracked - comptime constant, which has the destination type from here on
                    const gid = try state.refinements.appendEntity(try typeToRefinement(self.ty, state.refinements));
                    splatInitInternedValue(state.refinements, gid, self.ty);
                    state.results[index].refinement = gid;
                }
            },
            .fnptr => {},
        }

        try splat(.bitcast, state, index, self);
    }
};

/// Whether one value is seen as several of type `ty` by a cast, e.g. a struct as a `[*]const i32`. A pointer to a single
/// number, or to one struct of several, stays what it is, so that a use of what comes after it is reported.
fn holdsSeveral(refinements: *Refinements, gid: Gid, ty: Type) bool {
    return switch (refinements.at(gid).*) {
        .@"struct" => |s| ty != .@"struct" or ty.@"struct".type_id != s.type_id,
        .@"union" => |u| ty != .@"union" or ty.@"union".type_id != u.type_id,
        else => false,
    };
}

/// Whether an index counts the same elements after a pointer to an array is cast to a pointer to `ty`.
fn keepsElements(refinements: *Refinements, src_gid: Gid, ty: Type) bool {
    const src = refinements.at(src_gid);
    if (src.* != .pointer) return false;
    const array_gid = pointedToArray(refinements, src.pointer.info) orelse return true; // no elements to keep
    const array = refinements.at(array_gid).@"struct";
    const fields = array.fields;
    if (fields.len == 0) return true;
    const element_type = switch (ty) {
        // The first elements, or all of them. An index counts from the same one.
        .array => |array_type| if (array_type.len <= fields.len or array.is_sample) array_type.to.* else return false,
        // A pointer to one item, e.g. `*anyopaque`. It has to be cast again before it is indexed.
        else => if (typeMultiplicity(ty) == .region) ty else return true,
    };
    return switch (refinements.at(fields[0]).*) {
        .pointer, .pointer_union => element_type == .pointer,
        .optional => element_type == .optional,
        .@"struct" => |s| if (s.is_array) element_type == .array else element_type == .@"struct",
        else => false,
    };
}

/// Block creates a labeled scope that can be the target of `br` (break) instructions.
/// The block's result type is known from codegen; br instructions may override with actual value.
pub const Block = struct {
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create block result from type info
        const result_ref = try typeToRefinement(self.ty, state.refinements);
        const new_gid = try Inst.clobberInst(state.refinements, state.results, index, result_ref);
        splatInit(state.refinements, new_gid, state.ctx, .runtime);
        try splat(.block, state, index, self);
    }
};

/// Loop instruction - marks a loop construct. Result type is always noreturn.
/// The actual loop body execution is handled by Inst.loop() which calls the body function.
/// This tag handler just marks the instruction result as noreturn.
pub const Loop = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        // Loop result is always noreturn (loop body eventually br's out)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .noreturn = {} });
        try splat(.loop, state, index, .{});
    }
};

/// Repeat instruction - jumps back to parent loop.
/// Signals that one iteration completed and the loop should continue.
pub const Repeat = struct {
    loop_inst: usize, // which loop instruction to repeat to

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Repeat is noreturn (control transfers back to loop start)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .noreturn = {} });
        // Signal iteration completed via loop_completed flag if set
        if (state.loop_completed) |completed| {
            completed.* = true;
        }
        try splat(.repeat, state, index, self);
    }
};

/// Br (break) transfers control to a block, optionally carrying a value.
/// - `break :blk value` → src is .gid or .interned with the value
/// - `break :blk` (void) → src is .interned with .void type
pub const Br = struct {
    block: usize,
    /// Value being passed to the block.
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // A break materializes the block result value on this control-flow path.
        // It should produce a new value, not alias the carried source entity.
        switch (self.src) {
            .inst => |src| {
                const src_gid = state.results[src].refinement orelse return;
                state.results[self.block].refinement = try state.refinements.valueCopy(src_gid);
            },
            .interned => |interned| {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                    state.results[self.block].refinement = try state.refinements.valueCopy(global_gid);
                } else {
                    // Not tracked - comptime constant. Create refinement with .interned memory_safety.
                    const ref = try typeToRefinement(interned.ty, state.refinements);
                    const gid = try state.refinements.appendEntity(ref);
                    splatInitInternedValue(state.refinements, gid, interned.ty);
                    state.results[self.block].refinement = gid;
                }
            },
            // Function pointer constant - create fnptr refinement with choices
            .fnptr => |choices| {
                // Deep copy choices since fnptr provides compile-time slice
                const owned_choices = try state.ctx.allocator.dupe(FnInterpreter, choices);
                const fnptr_ref = Refinement{ .fnptr = .{ .choices = owned_choices } };
                const fnptr_gid = try state.refinements.appendEntity(fnptr_ref);
                // fnptrs are interned
                splatInitInterned(state.refinements, fnptr_gid);
                state.results[self.block].refinement = fnptr_gid;
            },
        }

        state.refinements.ended_block = .{ .block = self.block, .result = switch (self.src) {
            .interned => |interned| if (interned.value) |value| value != 0 else null,
            .inst, .fnptr => null, // not known
        } };

        // Check if this br targets a loop's exit block - if so, capture state
        // Walk loop_stack to find which loop (if any) owns the target block
        const ctx = state.ctx;
        const allocator = ctx.allocator;
        for (ctx.loop_stack.items) |*frame| {
            if (frame.block_idx == self.block) {
                if (frame.impossible_exit == index) {
                    state.branch_returns.?.* = true; // the condition of the loop is a branch
                    break;
                }
                // This br exits a loop - capture current state for merge
                const cloned_results = allocator.alloc(Inst, state.results.len) catch @panic("OOM");
                @memcpy(cloned_results, state.results);

                const cloned_refinements = allocator.create(Refinements) catch @panic("OOM");
                cloned_refinements.* = state.refinements.clone(allocator) catch @panic("OOM");

                const br_state = Context.LoopFrame.BrState{
                    .results = cloned_results,
                    .refinements = cloned_refinements,
                };

                // Add to this frame's br_states for the target block
                const gop = frame.br_states.getOrPut(allocator, self.block) catch @panic("OOM");
                if (!gop.found_existing) {
                    gop.value_ptr.* = .empty;
                }
                gop.value_ptr.append(allocator, br_state) catch @panic("OOM");

                // Mark this branch as "exiting" so cond_br merge excludes it
                // The state was captured to br_states, so it shouldn't participate
                // in the local cond_br merge
                if (state.branch_returns) |br| {
                    br.* = true;
                }
                break;
            }
        }

        try splat(.br, state, index, self);
        try Inst.collectJump(state, self.block);
    }

    /// Copy analysis state (memory_safety, undefined) from source entity to destination.
    /// This preserves the destination's type structure while updating its analysis state.
    fn copyAnalyteState(refns: *Refinements, dst_gid: Gid, src_gid: Gid) void {
        const dst = refns.at(dst_gid);
        const src = refns.at(src_gid);

        switch (dst.*) {
            .pointer => |*dp| {
                if (src.* == .pointer) {
                    const sp = src.pointer;
                    // Copy analyte (memory_safety, undefined)
                    dp.analyte = sp.analyte;
                    // Recursively copy pointee's analysis state
                    copyAnalyteState(refns, dp.to, sp.to);
                }
            },
            .scalar => |*ds| {
                if (src.* == .scalar) {
                    ds.* = src.scalar;
                }
            },
            .optional => |*d_opt| {
                if (src.* == .optional) {
                    copyAnalyteState(refns, d_opt.to, src.optional.to);
                }
            },
            .@"struct" => |*d_struct| {
                if (src.* == .@"struct") {
                    const s_struct = src.@"struct";
                    for (d_struct.fields, s_struct.fields) |df, sf| {
                        copyAnalyteState(refns, df, sf);
                    }
                }
            },
            else => {},
        }
    }
};

// DbgStmt is special: it updates the context's meta line/column for error reporting.
// It does NOT splat because no analysis needs to track debug statements.
pub const DbgStmt = struct {
    line: u32,
    column: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        try state.ctx.setLocation(state.ctx.base_line + self.line + 1, self.column);
    }
};

/// Params passed to analysis handlers for dbg_var_ptr.
pub const DbgVarPtrParams = struct {
    ptr: ?usize,
    name_id: u32,
};

/// DbgVarPtr associates a variable name with a pointer instruction.
/// Sets the name on the instruction for use in error messages.
///
/// NOTE: We still call splat() here because in AIR, dbg_var_ptr comes AFTER
/// the initial store instruction. Analysis modules need to retroactively update
/// their states with the variable name (e.g., undefined.setNameOnUndefined sets
/// name_when_set, memory_safety updates stack_ptr.name). Without this, error
/// messages would lack variable names.
///
pub const DbgVarPtr = struct {
    /// Index into results[] array for the pointer. Null when the pointer is comptime.
    ptr: ?usize,
    /// Name ID for the variable (looked up via ctx.getName)
    name_id: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        const inst = self.ptr orelse return;
        state.results[inst].name_id = self.name_id;
        try splat(.dbg_var_ptr, state, index, DbgVarPtrParams{ .ptr = self.ptr, .name_id = self.name_id });
    }
};

/// Parameters for dbg_var_val handler.
pub const DbgVarValParams = struct {
    ptr: ?usize,
    name_id: u32,
};

/// DbgVarVal associates a variable name with a VALUE (not a pointer).
/// Used for const bindings where the value is named directly rather than via a pointer.
/// Unlike dbg_var_ptr which targets alloc'd pointers, dbg_var_val targets the value
/// instruction directly (e.g., block results, function returns).
pub const DbgVarVal = struct {
    /// Index into results[] array for the value. Null when the value is comptime.
    ptr: ?usize,
    /// Name ID for the variable (looked up via ctx.getName)
    name_id: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        const inst = self.ptr orelse return;
        state.results[inst].name_id = self.name_id;
        try splat(.dbg_var_val, state, index, DbgVarValParams{ .ptr = self.ptr, .name_id = self.name_id });
    }
};

/// Parameters for dbg_arg_inline handler.
pub const DbgArgInlineParams = struct {
    ptr: ?usize,
    name_id: u32,
    is_pointer: bool,
};

/// DbgArgInline associates a variable name with an inlined function argument.
/// Unlike dbg_var_ptr, inlined arguments can be either pointers or values,
/// so this handler checks the refinement type and dispatches accordingly.
pub const DbgArgInline = struct {
    /// Index into results[] array for the argument. Null when comptime.
    ptr: ?usize,
    /// Name ID for the variable (looked up via ctx.getName)
    name_id: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        const inst = self.ptr orelse return;
        state.results[inst].name_id = self.name_id;

        // Check if the refinement is a pointer or a value
        const gid = state.results[inst].refinement orelse return;
        const ref = state.refinements.at(gid).*;
        const is_pointer = (ref == .pointer);

        try splat(.dbg_arg_inline, state, index, DbgArgInlineParams{
            .ptr = self.ptr,
            .name_id = self.name_id,
            .is_pointer = is_pointer,
        });
    }
};

/// Entity operation: CREATE-SEMIDEEP
/// Creates new entity via value copy from pointee.
///
/// Load dereferences a pointer and produces the value stored at that memory location.
/// Uses value-copy semantics: recursively copies values, but pointer targets are shared.
pub const Load = struct {
    /// Source pointer - instruction, interned variable, or interned constant
    ptr: Src,
    /// True if this load is part of a packed struct RMW (read-modify-write) pattern.
    /// When true, skip undefined checks - the subsequent store will define the field.
    is_packed_rmw: bool = false,
    /// Optional variable name ID from lookahead for dbg_var_val.
    /// When set, the load handler will use this name for error messages instead of origin.
    name_id: ?u32 = null,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get the pointer's refinement GID based on source type
        const ptr_gid: ?Gid = switch (self.ptr) {
            .inst => |ptr| state.results[ptr].refinement,
            .interned => |interned| blk: {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |gid| {
                    break :blk gid;
                }
                // Not tracked - comptime constant pointer, create refinement from type
                // interned.ty is the pointer type, so create that first
                const ptr_ref = try typeToRefinement(interned.ty, state.refinements);
                const ptr_gid_temp = try state.refinements.appendEntity(ptr_ref);
                // Initialize as interned - comptime constants have interned memory_safety
                splatInitInternedValue(state.refinements, ptr_gid_temp, interned.ty);
                // Now follow the pointer to get the pointee (same as tracked case)
                const pointee_gid = state.refinements.at(ptr_gid_temp).pointer.info.to;
                const new_gid = try state.refinements.valueCopy(pointee_gid);
                state.results[index].refinement = new_gid;
                try splat(.load, state, index, self);
                return;
            },
            .fnptr => return, // Can't load from function pointer
        };

        const effective_ptr_gid = ptr_gid orelse {
            // No pointer refinement - this is a bug, panic
            @panic("Load: pointer source has no refinement");
        };
        if (try narrowTargets(state.refinements, effective_ptr_gid)) |targets| {
            defer restoreTargets(state.refinements, effective_ptr_gid, targets);
            return self.apply(state, index);
        }

        // Follow pointer to get pointee
        const pointee_idx = switch (state.refinements.at(effective_ptr_gid).*) {
            .pointer => |p| p.info.to,
            .pointer_union => |p| blk: {
                if (p.members.len == 0) @panic("Load: pointer union has no members");
                break :blk p.members[0].to;
            },
            else => @panic("Load: expected pointer refinement"),
        };

        // Value copy: create new entity copying values, but pointers reference same target
        const new_idx = try state.refinements.valueCopy(pointee_idx);
        state.results[index].refinement = new_idx;
        try splat(.load, state, index, self);

        // The value can come from any of the places the pointer may refer to
        const ptr_ref = state.refinements.at(effective_ptr_gid).*;
        if (ptr_ref == .pointer_union) {
            for (ptr_ref.pointer_union.members[1..]) |member| absorbValue(state.refinements, new_idx, member.to);
        }
    }
};

/// Entity operation: CREATE-THAT-REFERENCES
/// Creates new pointer entity referencing existing field entity.
///
/// StructFieldPtr gets a pointer to a specific field within a struct or union.
/// Used by struct_field_ptr_index_N instructions.
/// Note: Zig AIR uses this for both struct and union field access.
pub const StructFieldPtr = struct {
    /// Base pointer to the struct or union - instruction or global
    base: Src,
    /// Index of the field to access
    field_index: usize,
    /// Result type (pointer to field type)
    ty: Type,
    /// Container type_id for fieldParentPtr validation
    type_id: u32 = 0,
    /// True if this is a packed struct field access.
    /// Packed structs use read-modify-write patterns that need special handling.
    is_packed: bool = false,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get the base pointer's refinement based on source type
        const base_ref: ?Gid = switch (self.base) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| blk: {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |gid| {
                    break :blk gid;
                }
                // Not tracked - comptime constant, use type info with interned memory_safety
                const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
                splatInitInterned(state.refinements, new_gid);
                try splat(.struct_field_ptr, state, index, self);
                return;
            },
            .fnptr => {
                // Function pointer base - use type info with interned memory_safety
                const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
                splatInitInterned(state.refinements, new_gid);
                try splat(.struct_field_ptr, state, index, self);
                return;
            },
        };

        const effective_base_ref = base_ref orelse {
            // Base has no refinement - use type info and initialize
            const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
            splatInit(state.refinements, new_gid, state.ctx, .runtime);
            try splat(.struct_field_ptr, state, index, self);
            return;
        };

        const base_refinement = state.refinements.at(effective_base_ref).*;
        if (base_refinement == .pointer_union) {
            const base_union = base_refinement.pointer_union;
            const members = try state.ctx.allocator.alloc(Refinement.PointerInfo, base_union.members.len);
            errdefer state.ctx.allocator.free(members);
            for (base_union.members, 0..) |base_member, member_index| {
                exported.describeNext(state, base_member.to, self.type_id);
                const container = state.refinements.at(base_member.to).*;
                const field_idx = switch (container) {
                    .@"struct" => |data| data.fields[self.field_index],
                    .@"union" => |data| data.fields[self.field_index] orelse
                        @panic("struct_field_ptr: pointer union member has inactive union field"),
                    else => |t| std.debug.panic("struct_field_ptr: pointer union member points to {s}", .{@tagName(t)}),
                };
                members[member_index] = .{
                    .to = field_idx,
                    .multiplicity = base_member.multiplicity,
                    .packed_field = if (self.is_packed) .{
                        .container_gid = base_member.to,
                        .field_index = self.field_index,
                    } else null,
                    .raw_bytes = base_member.raw_bytes,
                };
            }
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer_union = .{ .members = members } });
            try splat(.struct_field_ptr, state, index, self);
            return;
        }
        const container_idx = base_refinement.pointer.info.to;
        exported.describeNext(state, container_idx, self.type_id);
        const container = state.refinements.at(container_idx).*;

        switch (container) {
            .@"struct" => |data| {
                const field_idx = data.fields[self.field_index];
                if (self.is_packed) {
                    // For packed structs, track the field reference for RMW elision
                    const packed_ref = Refinements.Refinement.PackedFieldRef{
                        .container_gid = container_idx,
                        .field_index = self.field_index,
                    };
                    const ptr_gid = try state.refinements.createPointerToPackedField(field_idx, .{}, packed_ref);
                    state.results[index].refinement = ptr_gid;
                } else {
                    _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = field_idx } } });
                }
            },
            .@"union" => |data| {
                const field_idx = idx: {
                    if (data.fields[self.field_index]) |idx| break :idx idx;
                    // Field is inactive - create entity for it and initialize
                    // For tagged unions, the analysis module (variant_safety) will report the error
                    // For untagged unions, this creates the entity on first access
                    const new_field_ref = try typeToRefinement(self.ty.pointer.to.*, state.refinements);
                    const new_idx = try state.refinements.appendEntity(new_field_ref);
                    splatInit(state.refinements, new_idx, state.ctx, .runtime);
                    // Persist in union's fields array (for untagged unions, this is correct;
                    // for tagged unions, variant_safety will report error before this matters)
                    state.refinements.at(container_idx).@"union".fields[self.field_index] = new_idx;
                    break :idx new_idx;
                };
                _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = field_idx } } });
            },
            .scalar => {
                // Type mismatch - refinement is scalar but instruction expects struct/union.
                // This happens when bitcast changed the pointer type (e.g., from *Region(S1) to *S2).
                // Fall back to type info since the refinement structure doesn't match.
                const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
                splatInit(state.refinements, new_gid, state.ctx, .runtime);
            },
            else => |t| std.debug.panic("struct_field_ptr: expected struct or union, got {s}", .{@tagName(t)}),
        }

        try splat(.struct_field_ptr, state, index, self);
    }
};

/// Entity operation: CREATE-SEMIDEEP
/// Creates new entity via value copy from field.
///
/// StructFieldVal extracts a field value from a struct or union by value.
/// This is used when accessing `s.field` where `s` is a struct/union value (not a pointer).
/// Note: Zig AIR uses this for both struct and union field access.
pub const StructFieldVal = struct {
    /// Operand containing the struct or union value
    operand: ?usize,
    /// Index of the field to extract
    field_index: usize,
    /// Result type (the field's type)
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const operand = self.operand orelse {
            // Interned/global struct/union - use type info to create proper structure
            const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
            splatInit(state.refinements, new_gid, state.ctx, .runtime);
            try splat(.struct_field_val, state, index, self);
            return;
        };

        const container_ref = state.results[operand].refinement orelse {
            std.debug.panic("struct_field_val: operand instruction {d} has no refinement", .{operand});
        };

        // Get the struct or union and find the field
        switch (state.refinements.at(container_ref).*) {
            inline .@"struct", .@"union" => |data, container_tag| {
                // Get field index - for unions, create entity for inactive fields
                // (variant_safety analysis will report error via splat)
                const field_idx = idx: {
                    if (container_tag == .@"union") {
                        if (data.fields[self.field_index]) |idx| {
                            break :idx idx;
                        }
                        // Inactive field - create a fresh entity for structure
                        const new_field_ref = try typeToRefinement(self.ty, state.refinements);
                        const new_idx = try state.refinements.appendEntity(new_field_ref);
                        splatInit(state.refinements, new_idx, state.ctx, .runtime);
                        break :idx new_idx;
                    } else {
                        break :idx data.fields[self.field_index];
                    }
                };

                state.results[index].refinement = try state.refinements.valueCopy(field_idx);
                // Path derived from inst_tag (has operand and field_index) at error time
            },
            else => |t| std.debug.panic("struct_field_val: expected struct or union, got {s}", .{@tagName(t)}),
        }
        try splat(.struct_field_val, state, index, self);
    }
};

/// Entity operation: CREATE-THAT-REFERENCES
/// Creates new pointer entity referencing parent container.
///
/// FieldParentPtr gets a pointer to the parent container from a field pointer.
/// This is the inverse of struct_field_ptr - given a pointer to a field, it
/// computes a pointer to the containing struct/union.
/// Used by @fieldParentPtr builtin.
pub const FieldParentPtr = struct {
    /// Pointer to the field
    field_ptr: Src,
    /// Index of the field within the container
    field_index: usize,
    /// Result type (pointer to parent container)
    ty: Type,
    /// Container type_id for validation
    type_id: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create pointer to parent container using type info
        const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
        splatInit(state.refinements, new_gid, state.ctx, .runtime);
        try splat(.field_parent_ptr, state, index, self);
    }
};

/// Entity operation: STDLIB OVERRIDE
/// Models std.hash_map.HashMapUnmanaged.header().
///
/// The stdlib implementation assertively unwraps self.metadata.? based on
/// HashMap invariants that are not represented in ordinary AIR. This opcode
/// gives analysis modules a narrow hook for that assertion without weakening
/// general optional unwrap checking.
pub const HashMapHeader = struct {
    /// HashMap self value.
    self: Src,
    /// Return type, normally *Header.
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const result_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
        splatInit(state.refinements, result_gid, state.ctx, .runtime);
        try splat(.hashmap_header, state, index, self);
    }
};

/// Entity operation: CREATE-SEMIDEEP
/// Creates new entity via value copy from optional payload.
///
/// OptionalPayload extracts the inner value from an optional (e.g., `x.?` or `x orelse`).
/// Uses value-copy semantics: recursively copies values, but pointer targets are shared.
pub const OptionalPayload = struct {
    /// Source optional being unwrapped.
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        switch (self.src) {
            .inst => |src| {
                const src_ref_gid = state.results[src].refinement orelse return;
                const src_ref = state.refinements.at(src_ref_gid);

                state.results[index].refinement = try state.refinements.valueCopy(switch (src_ref.*) {
                    // Extract the payload from the optional (optional.to is the inner value)
                    .optional => |o| o.to,
                    // `if (p) |x|` with a C pointer, which isn't described as an optional
                    .pointer, .pointer_union => src_ref_gid,
                    else => |t| std.debug.panic("optional_payload: expected optional, got {s}", .{@tagName(t)}),
                });
            },
            .interned => |interned| {
                // Try to look up as tracked global first
                const global_gid = state.refinements.getGlobal(interned.ip_idx) orelse
                    @panic("OptionalPayload: interned constant not supported");
                const src_ref = state.refinements.at(global_gid);
                if (src_ref.* == .optional) {
                    state.results[index].refinement = try state.refinements.valueCopy(src_ref.optional.to);
                } else {
                    std.debug.panic("optional_payload: expected optional for global, got {s}", .{@tagName(src_ref.*)});
                }
            },
            .fnptr => {
                @panic("optional_payload: unexpected fnptr source");
            },
        }
        try splat(.optional_payload, state, index, self);
    }
};

/// OptionalPayloadPtr: *?T => *T
/// Takes a pointer to optional and returns a pointer to its payload.
/// The result points to the same payload as the optional, not a copy.
pub const OptionalPayloadPtr = struct {
    /// Source pointer to optional (*?T).
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        switch (self.src) {
            .inst => |src| {
                const src_ptr_gid = state.results[src].refinement orelse return;
                const src_ptr_ref = state.refinements.at(src_ptr_gid);

                if (src_ptr_ref.* == .pointer_union) {
                    const members = try state.refinements.list.allocator.dupe(Refinement.PointerInfo, src_ptr_ref.pointer_union.members);
                    for (members) |*member| member.* = .{ .to = state.refinements.at(member.to).optional.to };
                    _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer_union = .{ .members = members } });
                    try splat(.optional_payload_ptr, state, index, self);
                    return;
                }

                // src is *?T (pointer to optional) - must be a pointer
                // pointer.to points to the optional
                const optional_gid = src_ptr_ref.pointer.info.to;
                const optional_ref = state.refinements.at(optional_gid);

                // Follow to the optional
                if (optional_ref.* == .optional) {
                    // Get the payload entity and create a pointer to it
                    const payload_gid = optional_ref.optional.to;
                    state.results[index].refinement = try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
                        .to = payload_gid,
                    } } });
                } else {
                    std.debug.panic("optional_payload_ptr: expected pointer to optional, got pointer to {s}", .{@tagName(optional_ref.*)});
                }
            },
            .interned => |interned| {
                const global_ptr_gid = state.refinements.getGlobal(interned.ip_idx) orelse
                    @panic("OptionalPayloadPtr: interned constant not supported");
                const src_ptr_ref = state.refinements.at(global_ptr_gid);

                // Must be a pointer to optional
                const optional_gid = src_ptr_ref.pointer.info.to;
                const optional_ref = state.refinements.at(optional_gid);

                if (optional_ref.* == .optional) {
                    const payload_gid = optional_ref.optional.to;
                    state.results[index].refinement = try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
                        .to = payload_gid,
                    } } });
                } else {
                    std.debug.panic("optional_payload_ptr: expected global pointer to optional, got pointer to {s}", .{@tagName(optional_ref.*)});
                }
            },
            .fnptr => {
                @panic("optional_payload_ptr: unexpected fnptr source");
            },
        }
        try splat(.optional_payload_ptr, state, index, self);
    }
};

/// UnwrapErrunionPayloadPtr: *(E!T) => *T
/// Takes a pointer to error union and returns a pointer to its payload.
/// The result points to the same payload as the error union, not a copy.
pub const UnwrapErrunionPayloadPtr = struct {
    /// Source pointer to error union (*(E!T)).
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        switch (self.src) {
            .inst => |src| {
                const src_ptr_gid = state.results[src].refinement orelse return;
                const src_ptr_ref = state.refinements.at(src_ptr_gid);

                // src is *(E!T) (pointer to error union) - must be a pointer
                const errunion_gid = src_ptr_ref.pointer.info.to;
                const errunion_ref = state.refinements.at(errunion_gid);

                // Follow to the error union
                if (errunion_ref.* == .errorunion) {
                    // Get the payload entity and create a pointer to it
                    const payload_gid = errunion_ref.errorunion.to;
                    state.results[index].refinement = try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
                        .to = payload_gid,
                    } } });
                } else {
                    std.debug.panic("unwrap_errunion_payload_ptr: expected pointer to errorunion, got pointer to {s}", .{@tagName(errunion_ref.*)});
                }
            },
            .interned => |interned| {
                const global_ptr_gid = state.refinements.getGlobal(interned.ip_idx) orelse
                    @panic("UnwrapErrunionPayloadPtr: interned constant not supported");
                const src_ptr_ref = state.refinements.at(global_ptr_gid);

                // Must be a pointer to errorunion
                const errunion_gid = src_ptr_ref.pointer.info.to;
                const errunion_ref = state.refinements.at(errunion_gid);

                if (errunion_ref.* == .errorunion) {
                    const payload_gid = errunion_ref.errorunion.to;
                    state.results[index].refinement = try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
                        .to = payload_gid,
                    } } });
                } else {
                    std.debug.panic("unwrap_errunion_payload_ptr: expected global pointer to errorunion, got pointer to {s}", .{@tagName(errunion_ref.*)});
                }
            },
            .fnptr => {
                @panic("unwrap_errunion_payload_ptr: unexpected fnptr source");
            },
        }
        try splat(.unwrap_errunion_payload_ptr, state, index, self);
    }
};

/// Entity operation: MODIFY
/// Modifies the retval entity with the return value's state.
///
/// RetSafe returns a value from a function. "Safe" refers to safety-checked returns
/// (as opposed to naked/inline assembly returns).
///
/// Global Refinements Architecture:
/// - return_gid points to a slot in the refinements table
/// - Callee writes directly to that slot
/// - No copying between tables needed
pub const RetSafe = struct {
    /// Value being returned. Use .interned with .void for void returns.
    src: Src,
    /// True when an interned error union contains the error variant, so its
    /// structural payload is inactive rather than an interned value.
    is_error: bool = false,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const allocator = state.ctx.allocator;

        // Return instruction produces void (not a usable value)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);

        // Mark branch as returning (for merge exclusion)
        if (state.branch_returns) |br| {
            if (br.*) @panic("ret_safe: multiple returns in same branch");
            br.* = true;
        }

        // Splat runs FIRST - analyses mark allocations as returned, detect stack escapes, etc.
        // This must happen before cloning so the changes are captured in the cloned table.
        try splat(.ret_safe, state, index, self);

        // Clone the current refinements table for early_returns
        const cloned = try allocator.create(Refinements);
        cloned.* = try state.refinements.clone(allocator);
        cloned.returned = switch (self.src) {
            .interned => |interned| if (interned.value) |value| value != 0 else null,
            .inst, .fnptr => null, // not known
        };

        // Set the return value in the cloned table by overwriting the existing
        // return slot structure from the source table. clone() is the full-copy
        // boundary; return handling should not deep-copy a single value ad hoc.
        const return_gid = state.return_gid;
        switch (self.src) {
            .inst => |src| {
                const src_gid = state.results[src].refinement orelse @panic("return function requested uninitialized instruction value");
                try Refinement.copyToSlot(return_gid, state.refinements.at(src_gid).*, state.refinements, cloned);
            },
            .interned => |interned| {
                if (self.is_error) {
                    // Like wrap_errunion_err. Other payloads are marked by the analyses.
                    const payload_gid = cloned.at(return_gid).errorunion.to;
                    if (cloned.at(payload_gid).* == .void) cloned.at(payload_gid).* = .unimplemented;
                    splatInitErrorReturn(cloned, return_gid);
                } else
                // Try to look up as tracked global first
                if (cloned.getGlobal(interned.ip_idx)) |global_gid| {
                    // Return an interned variable by overwriting the cloned return slot
                    // from the original global value.
                    try Refinement.copyToSlot(return_gid, state.refinements.at(global_gid).*, state.refinements, cloned);
                } else {
                    // Not tracked - comptime return value
                    if (interned.ty == .void) {
                        cloned.freeValue(cloned.at(return_gid));
                        cloned.at(return_gid).* = .void;
                    } else if (interned.ty == .undefined) {
                        // Explicitly undefined value - mark as undefined
                        // NOTE: Must evaluate typeToRefinement BEFORE cloned.at() to avoid
                        // dangling pointer if typeToRefinement causes list reallocation.
                        const ref = try typeToRefinement(interned.ty, cloned);
                        cloned.freeValue(cloned.at(return_gid));
                        cloned.at(return_gid).* = ref;
                        splatInit(cloned, return_gid, state.ctx, .undefined);
                    } else {
                        // Non-void, non-undefined comptime value (constants, null) - interned
                        // NOTE: Must evaluate typeToRefinement BEFORE cloned.at() to avoid
                        // dangling pointer if typeToRefinement causes list reallocation.
                        const ref = try typeToRefinement(interned.ty, cloned);
                        cloned.freeValue(cloned.at(return_gid));
                        cloned.at(return_gid).* = ref;
                        splatInitInternedValue(cloned, return_gid, interned.ty);
                        splatInitInternedReturn(cloned, return_gid, interned.ty, state.ctx);
                    }
                }
            },
            .fnptr => |choices| {
                // Return a function pointer constant by replacing the cloned slot.
                const owned_choices = try allocator.dupe(FnInterpreter, choices);
                cloned.freeValue(cloned.at(return_gid));
                cloned.at(return_gid).* = .{ .fnptr = .{ .choices = owned_choices } };
                // fnptrs are interned
                splatInitInterned(cloned, return_gid);
            },
        }

        // Append cloned state to early_returns (merging happens at function end)
        if (state.early_returns) |early_returns| {
            try early_returns.append(allocator, State{
                .ctx = state.ctx,
                .results = state.results,
                .refinements = cloned,
                .return_gid = state.return_gid,
                .shared_len = @intCast(state.refinements.list.items.len),
            });
        } else {
            // No early_returns tracking - fall back to writing directly to return slot
            // Move the cloned value into the original slot, then clear the clone
            // so deinit does not double-free owned field buffers.
            state.refinements.at(return_gid).* = cloned.at(return_gid).*;
            cloned.at(return_gid).* = .{ .scalar = .{} }; // Clear to prevent double-free in deinit
            cloned.deinit();
            allocator.destroy(cloned);
        }
    }
};

/// RetPtr returns a pointer to the return value storage.
/// Used for large return values (structs, unions) where caller provides storage.
///
/// Global Refinements Architecture:
/// - return_gid points to a slot in the refinements table
/// - ret_ptr creates a pointer to a local entity for building up the return value
/// - ret_load will copy the built-up value to return_gid
pub const RetPtr = struct {
    /// The return value type (pointee type, not pointer type)
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create a local entity for the return value based on type
        const return_ref = try typeToRefinement(self.ty, state.refinements);
        const return_idx = try state.refinements.appendEntity(return_ref);
        splatInit(state.refinements, return_idx, state.ctx, .runtime);

        // Create a pointer to this entity as the result
        const ptr_gid = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = return_idx } } });
        splatInit(state.refinements, ptr_gid, state.ctx, .runtime);

        try splat(.ret_ptr, state, index, self);
    }
};

/// RetLoad loads from ret_ptr to complete the return.
/// Copies the return value entity to the return slot.
///
/// Global Refinements Architecture:
/// - return_gid points to a slot in the refinements table
/// - Just copy the value from ret_ptr's target to return_gid
pub const RetLoad = struct {
    /// The ret_ptr instruction index
    ptr: usize,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const allocator = state.ctx.allocator;

        // Return instruction produces void (not a usable value)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);

        // Mark branch as returning (for merge exclusion)
        if (state.branch_returns) |br| {
            if (br.*) @panic("ret_load: multiple returns in same branch");
            br.* = true;
        }

        // Get the entity from ret_ptr's pointer
        const ptr_ref = state.results[self.ptr].refinement orelse @panic("ret_load: ret_ptr has no refinement");
        const pointee_idx = state.refinements.at(ptr_ref).pointer.info.to;

        // Clone the current refinements table for early_returns
        const cloned = try allocator.create(Refinements);
        cloned.* = try state.refinements.clone(allocator);

        // Set the return value in the cloned table by overwriting the existing
        // return slot from the source table.
        const return_gid = state.return_gid;
        try Refinement.copyToSlot(return_gid, state.refinements.at(pointee_idx).*, state.refinements, cloned);

        // Append cloned state to early_returns (merging happens at function end)
        if (state.early_returns) |early_returns| {
            try early_returns.append(allocator, State{
                .ctx = state.ctx,
                .results = state.results,
                .refinements = cloned,
                .return_gid = state.return_gid,
                .shared_len = @intCast(state.refinements.list.items.len),
            });
        } else {
            // No early_returns tracking - fall back to writing directly to return slot
            // Move the cloned value into the original slot, then clear the clone
            // so deinit does not double-free owned field buffers.
            state.refinements.at(return_gid).* = cloned.at(return_gid).*;
            cloned.at(return_gid).* = .{ .scalar = .{} }; // Clear to prevent double-free in deinit
            cloned.deinit();
            allocator.destroy(cloned);
        }

        try splat(.ret_load, state, index, self);
    }
};

/// Entity operation: MODIFY
/// Modifies the pointee entity with the stored value's state.
///
/// Store writes a value through a pointer. The store instruction itself is void.
///
/// AIR Semantics:
/// - `ptr` is the instruction containing a pointer entity (from alloc, arg, etc.)
/// - `src` is the instruction containing the value to store (may be null for constants)
///
/// Entity Structure:
/// - The ptr instruction contains a pointer entity: .pointer = { .to = pointee_idx }
/// - Analyses follow the pointer to get the pointee entity
/// - The pointee's analysis fields (undefined, memory_safety) are updated
///
/// Interprocedural Pointer Args:
/// For `fn set_value(ptr: *u8) { ptr.* = 5; }`:
/// - After arg, instruction 0 contains P1' (copy of caller's pointer) -> S1' (copy of pointee)
/// - store(ptr=0) follows P1' to S1' and marks S1'.undefined = defined
/// - On function close, backPropagate propagates S1's state back to caller via caller_ref
///
/// We do NOT modify the ptr instruction's refinement - it still points to the same
/// pointer entity. We only update the pointee's analysis state.
/// Update .to references from dest to match src.
/// Used when storing a struct to ensure pointer/optional/etc fields share targets.
/// Point a pointer slot at everything the source pointer may point at. Either side
/// may be a pointer union. The slot keeps its own GID and analysis state.
fn retargetPointerSlot(refinements: *Refinements, dest_gid: Gid, src_gid: Gid) void {
    if (dest_gid == src_gid) return;
    const allocator = refinements.list.allocator;
    const dest = refinements.at(dest_gid);
    const analyte = switch (dest.*) {
        .pointer => |p| p.analyte,
        .pointer_union => |p| p.analyte,
        else => @panic("retargetPointerSlot: destination is not a pointer"),
    };
    const new_value: Refinement = switch (refinements.at(src_gid).*) {
        .pointer => |p| .{ .pointer = .{ .gid = dest_gid, .analyte = analyte, .info = p.info } },
        .pointer_union => |p| .{ .pointer_union = .{
            .gid = dest_gid,
            .analyte = analyte,
            .members = allocator.dupe(Refinement.PointerInfo, p.members) catch @panic("out of memory"),
        } },
        else => @panic("retargetPointerSlot: source is not a pointer"),
    };
    const multiplicity = dest.getMultiplicity(); // describes the slot, not the value
    if (dest.* == .pointer_union) allocator.free(dest.pointer_union.members);
    dest.* = new_value;
    dest.setMultiplicity(multiplicity);
}

fn updateFieldReferences(refinements: *Refinements, dest_gid: Gid, src_gid: Gid) void {
    const dest_ref = refinements.at(dest_gid);
    const src_ref = refinements.at(src_gid);

    switch (dest_ref.*) {
        .pointer => |*p| {
            if (src_ref.* == .pointer) {
                // Share the same target
                p.info.to = src_ref.pointer.info.to;
                p.info.empty = src_ref.pointer.info.empty;
                p.info.len = src_ref.pointer.info.len;
                p.info.whole = src_ref.pointer.info.whole;
                p.info.raw_bytes = src_ref.pointer.info.raw_bytes;
            } else if (src_ref.* == .pointer_union) {
                retargetPointerSlot(refinements, dest_gid, src_gid);
            }
        },
        .pointer_union => {
            if (src_ref.* != .pointer and src_ref.* != .pointer_union) return;
            retargetPointerSlot(refinements, dest_gid, src_gid);
        },
        .optional => |*o| {
            if (src_ref.* == .optional) {
                o.to = src_ref.optional.to;
            }
        },
        .errorunion => |*e| {
            if (src_ref.* == .errorunion) {
                e.to = src_ref.errorunion.to;
            }
        },
        .@"struct" => |*dest_struct| {
            if (src_ref.* == .@"struct") {
                const src_struct = src_ref.@"struct";
                dest_struct.iteration = src_struct.iteration;
                for (dest_struct.fields, src_struct.fields) |dest_field_gid, src_field_gid| {
                    updateFieldReferences(refinements, dest_field_gid, src_field_gid);
                }
            }
        },
        .@"union" => |dest_union| {
            if (src_ref.* == .@"union") {
                const src_union = src_ref.@"union";
                for (dest_union.fields, src_union.fields) |maybe_dest, maybe_src| {
                    if (maybe_dest) |dest_field_gid| {
                        if (maybe_src) |src_field_gid| {
                            updateFieldReferences(refinements, dest_field_gid, src_field_gid);
                        }
                    }
                }
            }
        },
        .allocator => {
            if (src_ref.* == .allocator) {
                Refinement.clobber_structured_idx(dest_gid, refinements, src_ref.*, refinements) catch @panic("out of memory");
            }
        },
        .hashmap => {
            if (src_ref.* == .hashmap) {
                Refinement.clobber_structured_idx(dest_gid, refinements, src_ref.*, refinements) catch @panic("out of memory");
            }
        },
        // Scalars and fnptrs don't have .to references.
        .scalar, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
    }
}

fn retargetRefinementEdges(refinements: *Refinements, old_gid: Gid, new_gid: Gid) void {
    for (refinements.list.items) |*ref| {
        switch (ref.*) {
            .pointer => |*pointer| {
                if (pointer.info.to == old_gid) pointer.info.to = new_gid;
            },
            .pointer_union => |*pointer_union| {
                for (pointer_union.members) |*member| {
                    if (member.to == old_gid) member.to = new_gid;
                }
            },
            inline .optional, .errorunion => |*indirected| {
                if (indirected.to == old_gid) indirected.to = new_gid;
            },
            .@"struct" => |aggregate| {
                for (@constCast(aggregate.fields)) |*field_gid| {
                    if (field_gid.* == old_gid) field_gid.* = new_gid;
                }
            },
            .@"union" => |aggregate| {
                for (@constCast(aggregate.fields)) |*maybe_field_gid| {
                    if (maybe_field_gid.* == old_gid) maybe_field_gid.* = new_gid;
                }
            },
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }
}

/// The tracked array that a pointer or slice refers to. Null for other memory, and for memory
/// that is accessed as raw bytes.
fn pointedToArray(refinements: *Refinements, info: Refinement.PointerInfo) ?Gid {
    if (info.raw_bytes != null) return null;
    const target = refinements.at(info.to);
    if (target.* != .@"struct" or !target.@"struct".is_array) return null;
    return info.to;
}

/// Give up telling the elements of an array apart. All of them become the first element, which
/// then holds what any of them held.
fn collapseArray(refinements: *Refinements, array_gid: Gid) void {
    const array = refinements.at(array_gid).@"struct";
    if (array.fields.len == 0 or !array.hasSeparateElements()) return;
    const shared_gid = array.fields[0];
    for (array.fields[1..]) |element_gid| {
        absorbValue(refinements, shared_gid, element_gid);
        // Also replaces the field, and lets pointers to the element refer to the shared one
        retargetRefinementEdges(refinements, element_gid, shared_gid);
    }
}

/// Turn an array into a sampled one. The last field becomes what any of the elements after the
/// second can be.
pub fn sampleElements(refinements: *Refinements, array_gid: Gid) !void {
    const allocator = refinements.list.allocator;
    const all = refinements.at(array_gid).@"struct".fields;
    const kept = try allocator.dupe(Gid, all[0..Refinements.sample_len]); // codegen only samples longer arrays
    for (all[Refinements.sample_len..]) |element_gid| {
        absorbValue(refinements, kept[kept.len - 1], element_gid);
        retargetRefinementEdges(refinements, element_gid, kept[kept.len - 1]);
    }
    const array = &refinements.at(array_gid).@"struct";
    allocator.free(array.fields);
    array.fields = kept;
    array.is_sample = true;
}

/// Turn a sampled array into one with `len` elements that can't be told apart.
pub fn shareElements(refinements: *Refinements, array_gid: Gid, len: usize) !void {
    collapseArray(refinements, array_gid);
    const allocator = refinements.list.allocator;
    const array = &refinements.at(array_gid).@"struct";
    const fields = try allocator.alloc(Gid, len);
    @memset(fields, array.fields[0]);
    allocator.free(array.fields);
    array.fields = fields;
    array.is_sample = false;
}

fn isTrackedArray(refinements: *Refinements, gid: Gid) bool {
    const ref = refinements.at(gid);
    return ref.* == .@"struct" and ref.@"struct".is_array;
}

/// The entity that stands for every element of an array, also of the arrays in it.
fn collapseToElement(refinements: *Refinements, array_gid: Gid) Gid {
    var gid = array_gid;
    while (isTrackedArray(refinements, gid)) {
        collapseArray(refinements, gid);
        gid = refinements.at(gid).@"struct".fields[0]; // codegen only tracks arrays with elements
    }
    return gid;
}

pub fn collapsePointedToArrays(refinements: *Refinements, pointer_gid: Gid) void {
    switch (refinements.at(pointer_gid).*) {
        .pointer => |p| if (pointedToArray(refinements, p.info)) |array_gid| collapseArray(refinements, array_gid),
        .pointer_union => |p| for (p.members) |member| {
            if (pointedToArray(refinements, member)) |array_gid| collapseArray(refinements, array_gid);
        },
        else => {},
    }
}

/// Let the value at `dst_gid` stand for either itself or the value at `src_gid`, which has the same type.
fn absorbValue(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
    if (dst_gid == src_gid) return;
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "absorb_value")) Analysis.absorb_value(refinements, dst_gid, src_gid);
    }
    const src = refinements.at(src_gid).*;
    switch (refinements.at(dst_gid).*) {
        .pointer, .pointer_union => addPointerCandidates(refinements, dst_gid, src_gid),
        .optional => |o| if (src == .optional) absorbValue(refinements, o.to, src.optional.to),
        .errorunion => |e| if (src == .errorunion) absorbValue(refinements, e.to, src.errorunion.to),
        .@"struct" => |s| if (src == .@"struct") {
            for (s.fields, src.@"struct".fields) |dst_field, src_field| absorbValue(refinements, dst_field, src_field);
        },
        // Only the state of the first value is kept for these. Codegen doesn't track arrays of them.
        .@"union", .allocator, .hashmap, .fnptr => {},
        // These have no targets
        .scalar, .recursive, .void, .noreturn, .unimplemented => {},
    }
}

/// Let the values in a slot also point to everything that `src_gid` points to. Unlike a store,
/// this keeps what the slot pointed to.
fn addTargets(refinements: *Refinements, slot_gid: Gid, src_gid: Gid) !void {
    if (slot_gid == src_gid) return;
    const src = refinements.at(src_gid).*;
    switch (refinements.at(slot_gid).*) {
        .pointer, .pointer_union => addPointerCandidates(refinements, slot_gid, src_gid),
        .optional => |o| switch (src) {
            .optional => |src_optional| try addTargets(refinements, o.to, src_optional.to),
            // A pointer is stored to an optional pointer
            .pointer, .pointer_union => try addTargets(refinements, o.to, src_gid),
            else => {},
        },
        .errorunion => |e| if (src == .errorunion) try addTargets(refinements, e.to, src.errorunion.to),
        .@"struct" => |s| if (src == .@"struct") {
            for (s.fields, src.@"struct".fields) |slot_field, src_field| try addTargets(refinements, slot_field, src_field);
        },
        else => {},
    }
}

/// Add everything that the pointer at `src_gid` may point at to the candidates of the pointer at
/// `dst_gid`. A pointer that nothing was assigned to has no candidates.
fn addPointerCandidates(refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
    const src = refinements.at(src_gid);
    if (src.* != .pointer and src.* != .pointer_union) return; // e.g. an integer cast to a pointer
    const allocator = refinements.list.allocator;
    const multiplicity = refinements.at(dst_gid).getMultiplicity();
    var members: std.ArrayListUnmanaged(Refinement.PointerInfo) = .empty;
    defer members.deinit(allocator);
    for ([_]Gid{ dst_gid, src_gid }) |gid| {
        for (pointerCandidates(refinements, gid)) |pointer_info| {
            var candidate = pointer_info;
            candidate.multiplicity = multiplicity; // describes the slot, not the target
            if (isUnassignedTarget(refinements, candidate.to)) continue;
            addCandidate(allocator, &members, candidate) catch @panic("out of memory");
        }
    }
    if (members.items.len == 0) return; // neither was assigned

    const dst = refinements.at(dst_gid);
    const analyte = switch (dst.*) {
        inline .pointer, .pointer_union => |p| p.analyte,
        else => unreachable, // the caller only passes pointers
    };
    const new_value: Refinement = if (members.items.len == 1)
        .{ .pointer = .{ .gid = dst_gid, .analyte = analyte, .info = members.items[0] } }
    else
        .{ .pointer_union = .{
            .gid = dst_gid,
            .analyte = analyte,
            .members = allocator.dupe(Refinement.PointerInfo, members.items) catch @panic("out of memory"),
        } };
    if (dst.* == .pointer_union) allocator.free(dst.pointer_union.members);
    dst.* = new_value;
}

pub const Store = struct {
    /// Pointer being stored through - can be local inst, global (interned), or constant.
    ptr: Src,
    /// Source value being stored.
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);

        // Get pointer GID and follow to pointee
        const ptr_gid: ?Gid = switch (self.ptr) {
            .inst => |ptr| state.results[ptr].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        const effective_ptr_gid = ptr_gid orelse {
            try splat(.store, state, index, self);
            return;
        };
        if (try narrowTargets(state.refinements, effective_ptr_gid)) |targets| {
            defer restoreTargets(state.refinements, effective_ptr_gid, targets);
            return self.apply(state, index);
        }
        const ptr_ref = state.refinements.at(effective_ptr_gid);
        if (ptr_ref.* == .pointer_union) {
            // Scalar writes through a multipointer conceptually execute for every
            // possible destination. Analysis handlers fan out the state update.
            try splat(.store, state, index, self);
            // Only one destination really gets the value, so all of them keep their targets.
            const stored_gid = switch (self.src) {
                .inst => |src| state.results[src].refinement orelse return, // e.g. a value of a void call
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return, // points to constants
                .fnptr => return, // has no target
            };
            for (state.refinements.at(effective_ptr_gid).pointer_union.members) |member| {
                try addTargets(state.refinements, member.to, stored_gid);
            }
            return;
        }
        if (ptr_ref.* != .pointer) {
            try splat(.store, state, index, self);
            return;
        }
        const pointee_gid = ptr_ref.pointer.info.to;

        // Get source refinement GID
        const src_gid: ?Gid = switch (self.src) {
            .inst => |src| state.results[src].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };

        // An array can be tracked on one side only, e.g. if the other is part of a longer array.
        // Then both sides use one element that stands for all of them.
        if (src_gid) |gid| {
            const dst_is_array = isTrackedArray(state.refinements, pointee_gid);
            const src_is_array = isTrackedArray(state.refinements, gid);
            const is_part_of_sample = dst_is_array and src_is_array and
                state.refinements.at(pointee_gid).@"struct".is_sample != state.refinements.at(gid).@"struct".is_sample;
            if (src_is_array and (!dst_is_array or is_part_of_sample)) {
                // The array itself keeps its elements
                const element_gid = collapseToElement(state.refinements, try state.refinements.valueCopy(gid));
                const src_inst = self.src.inst; // globals are pointers, not arrays
                state.results[src_inst].refinement = element_gid;
                defer state.results[src_inst].refinement = gid;
                return self.apply(state, index);
            }
            if (dst_is_array and !src_is_array) {
                const element_gid = collapseToElement(state.refinements, pointee_gid);
                state.refinements.at(effective_ptr_gid).pointer.info.to = element_gid;
                defer state.refinements.at(effective_ptr_gid).pointer.info.to = pointee_gid;
                return self.apply(state, index);
            }
        }
        const pointee = state.refinements.at(pointee_gid);

        // IMPORTANT: Call splat BEFORE structural updates!
        // Analysis handlers (like undefined_safety.store) read ptr_ref.pointer.info.to
        // to find the destination. If we modify it first, they would copy from
        // source to source instead of source to destination.
        //
        // Privileged identity refinements are stored by retargeting the slot to
        // the canonical entity after analyses observe the original destination.
        // An array whose elements are one entity can only take over what all elements of the source have in common.
        if (src_gid) |gid| {
            const src_ref = state.refinements.at(gid);
            const shares_elements = pointee.* == .@"struct" and pointee.@"struct".is_array and !pointee.@"struct".hasSeparateElements();
            if (shares_elements and src_ref.* == .@"struct" and src_ref.@"struct".is_array) collapseArray(state.refinements, gid);
        }
        const is_identity = if (src_gid) |gid| switch (state.refinements.at(gid).*) {
            .allocator, .hashmap => true,
            else => false,
        } else false;
        if (src_gid == null) {
            try prepareInternedUnionStore(state, pointee_gid, self.src);
            if (self.src == .interned) try retargetToConstant(state.refinements, pointee_gid, self.src.interned.ty);
        }
        if (!is_identity) {
            try splat(.store, state, index, self);
        }

        // Update structural .to fields when storing compatible types
        // This ensures that loads through the destination reach the correct target
        if (src_gid) |src_ref| {
            const src = state.refinements.at(src_ref);

            // IDENTITY: privileged refinements are canonical runtime objects.
            // IMPORTANT: Call splat BEFORE identity update so undefined_safety.store
            // marks the ORIGINAL pointee (struct field) as defined, not the source.
            if (src.* == .allocator or src.* == .hashmap) {
                try splat(.store, state, index, self);
                retargetRefinementEdges(state.refinements, pointee_gid, src_ref);
                return;
            }

            switch (pointee.*) {
                .pointer => |*p| {
                    // Storing pointer into pointer slot - share the target
                    if (src.* == .pointer) {
                        p.info.to = src.pointer.info.to;
                        p.info.raw_bytes = src.pointer.info.raw_bytes;
                        p.info.packed_field = src.pointer.info.packed_field;
                        p.info.empty = src.pointer.info.empty;
                        p.info.len = src.pointer.info.len;
                        p.info.whole = src.pointer.info.whole;
                    } else if (src.* == .pointer_union) {
                        retargetPointerSlot(state.refinements, pointee_gid, src_ref);
                    }
                },
                .pointer_union => {
                    if (src.* == .pointer or src.* == .pointer_union) {
                        retargetPointerSlot(state.refinements, pointee_gid, src_ref);
                    }
                },
                // valueCopy can move the table, so look the slot up again after copying.
                .optional => {
                    // Storing into an existing optional slot mutates the destination value.
                    // Do not alias the source payload subtree directly.
                    if (src.* == .optional) {
                        const payload_gid = try state.refinements.valueCopy(src.optional.to);
                        state.refinements.at(pointee_gid).optional.to = payload_gid;
                    } else if (src.* == .pointer or src.* == .pointer_union) {
                        // Storing pointer into optional<pointer> slot (e.g., `?*T = ptr`)
                        // installs a copied pointer value as the optional payload.
                        const payload_gid = try state.refinements.valueCopy(src_ref);
                        state.refinements.at(pointee_gid).optional.to = payload_gid;
                    }
                },
                .errorunion => {
                    // Storing into an existing errorunion slot mutates the destination value.
                    // Do not alias the source payload subtree directly.
                    if (src.* == .errorunion) {
                        const payload_gid = try state.refinements.valueCopy(src.errorunion.to);
                        state.refinements.at(pointee_gid).errorunion.to = payload_gid;
                    }
                },
                .@"struct" => |*dest_struct| {
                    // Storing struct into struct slot - update field .to references.
                    // For pointer/optional/errorunion fields, the destination
                    // should reference the same targets as the source.
                    if (src.* == .@"struct") {
                        const src_struct = src.@"struct";
                        dest_struct.iteration = src_struct.iteration;
                        for (dest_struct.fields, src_struct.fields) |dest_field_gid, src_field_gid| {
                            updateFieldReferences(state.refinements, dest_field_gid, src_field_gid);
                        }
                    }
                },
                .@"union" => {
                    // Storing a union value replaces the fields of the destination. Which one is
                    // active is copied by variant_safety.
                    if (src.* == .@"union") {
                        const src_fields = src.@"union".fields;
                        for (src_fields, 0..) |src_field, i| {
                            const field_gid = if (src_field) |gid| try state.refinements.valueCopy(gid) else null;
                            state.refinements.at(pointee_gid).@"union".fields[i] = field_gid;
                        }
                    }
                },
                else => {},
            }
        }
    }
};

fn isUnassignedTarget(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "is_unassigned_target")) return Analysis.is_unassigned_target(refinements, gid);
    }
    comptime unreachable;
}

/// Whether the entity has all the levels of `ty`. Where a type refers to itself, it ends in a
/// placeholder, and that of a constant can end further down than that of the memory it is stored to.
pub fn hasStructureOf(refinements: *Refinements, gid: Gid, ty: Type) bool {
    const ref = refinements.at(gid);
    return switch (ty) {
        .undefined => |inner| hasStructureOf(refinements, gid, inner.to.*),
        .pointer => |pointer| ref.* == .pointer and hasStructureOf(refinements, ref.pointer.info.to, pointer.to.*),
        .optional, .null => |optional| ref.* == .optional and hasStructureOf(refinements, ref.optional.to, optional.to.*),
        .errorunion => |errorunion| ref.* == .errorunion and hasStructureOf(refinements, ref.errorunion.to, errorunion.to.*),
        .@"struct" => |struct_type| ref.* == .@"struct" and ref.@"struct".fields.len == struct_type.fields.len and
            for (ref.@"struct".fields, struct_type.fields) |field_gid, field_type| {
                if (!hasStructureOf(refinements, field_gid, field_type)) break false;
            } else true,
        .array => |array_type| ref.* == .@"struct" and ref.@"struct".fields.len == array_type.len and
            for (ref.@"struct".fields) |field_gid| {
                if (!hasStructureOf(refinements, field_gid, array_type.to.*)) break false;
            } else true,
        // Nothing below these is created from the type
        .@"union", .scalar, .allocator, .hashmap, .fnptr, .void, .unimplemented => ref.* != .recursive,
        .recursive => ref.* == .recursive,
    };
}

/// Let every pointer in a slot point to constant memory, for a store of a constant of type `ty`.
/// What it pointed to before is separate memory, which other pointers can still refer to.
fn retargetToConstant(refinements: *Refinements, slot_gid: Gid, ty: Type) !void {
    switch (ty) {
        .pointer => |pointer| {
            const slot = refinements.at(slot_gid).*;
            if (slot != .pointer and slot != .pointer_union) return; // the slot was reinterpreted
            const target_type = pointer.to.*;
            const is_reusable = slot == .pointer and isUnassignedTarget(refinements, slot.pointer.info.to) and
                hasStructureOf(refinements, slot.pointer.info.to, target_type);
            const target_gid = if (is_reusable)
                slot.pointer.info.to
            else
                try refinements.appendEntity(try typeToRefinement(target_type, refinements));
            splatInitInternedValue(refinements, target_gid, target_type);
            const analyte = switch (slot) {
                inline .pointer, .pointer_union => |p| p.analyte,
                else => unreachable,
            };
            if (slot == .pointer_union) refinements.list.allocator.free(slot.pointer_union.members);
            refinements.at(slot_gid).* = .{ .pointer = .{
                .gid = slot_gid,
                .analyte = analyte,
                .info = .{ .to = target_gid, .empty = pointer.empty },
            } };
        },
        .array => |array_type| {
            const slot = refinements.at(slot_gid).*;
            if (slot != .@"struct") return;
            for (slot.@"struct".fields) |field_gid| try retargetToConstant(refinements, field_gid, array_type.to.*);
        },
        .@"struct" => |struct_type| {
            const slot = refinements.at(slot_gid).*;
            if (slot != .@"struct") return;
            for (slot.@"struct".fields, struct_type.fields) |field_gid, field_type| {
                try retargetToConstant(refinements, field_gid, field_type);
            }
        },
        .optional => |optional_type| {
            const slot = refinements.at(slot_gid).*;
            if (slot != .optional) return;
            try retargetToConstant(refinements, slot.optional.to, optional_type.to.*);
        },
        // The type doesn't say whether an error union constant has a payload. The others have no pointer.
        else => {},
    }
}

fn prepareInternedUnionStore(state: State, pointee_gid: Gid, src: Src) !void {
    const interned = switch (src) {
        .interned => |interned| interned,
        .inst, .fnptr => return,
    };
    const field_index = interned.active_union_field orelse return;

    const pointee = state.refinements.at(pointee_gid);
    if (pointee.* != .@"union") return;
    const union_type = switch (interned.ty) {
        .@"union" => |union_type| union_type,
        else => return,
    };
    if (field_index >= pointee.@"union".fields.len or field_index >= union_type.variants.len) return;

    const fields = state.refinements.at(pointee_gid).@"union".fields;
    for (fields) |*field| field.* = null;

    const field_ref = try typeToRefinement(union_type.variants[field_index], state.refinements);
    const field_gid = try state.refinements.appendEntity(field_ref);
    splatInitInternedValue(state.refinements, field_gid, union_type.variants[field_index]);
    state.refinements.at(pointee_gid).@"union".fields[field_index] = field_gid;
}

/// Entity operation: CREATE-SEMIDEEP
/// Creates new entity via value copy from error union payload.
///
/// UnwrapErrunionPayload extracts the success value from an error union (e.g., `try x` or `x catch`).
/// Uses value-copy semantics: recursively copies values, but pointer targets are shared.
pub const UnwrapErrunionPayload = struct {
    /// Source error union being unwrapped.
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        switch (self.src) {
            .inst => |src| {
                // Get the errorunion refinement and extract its payload
                const src_gid = state.results[src].refinement orelse
                    std.debug.panic("unwrap_errunion_payload: source inst {d} has no refinement", .{src});
                const src_ref = state.refinements.at(src_gid).*;
                // errorunion's .to points to the payload entity
                const payload_gid = src_ref.errorunion.to;
                state.results[index].refinement = try state.refinements.valueCopy(payload_gid);
            },
            .interned => |interned| {
                // Try to look up as tracked global first
                const global_gid = state.refinements.getGlobal(interned.ip_idx) orelse
                    @panic("UnwrapErrunionPayload: interned constant not supported");
                const src_ref = state.refinements.at(global_gid).*;
                const payload_gid = src_ref.errorunion.to;
                state.results[index].refinement = try state.refinements.valueCopy(payload_gid);
            },
            .fnptr => {
                std.debug.panic("unwrap_errunion_payload: fnptr sources not supported", .{});
            },
        }
        try splat(.unwrap_errunion_payload, state, index, self);
    }
};

/// Entity operation: CREATE
/// Creates an error union containing a payload value (success case).
///
/// WrapErrunionPayload takes a payload value and wraps it in an error union.
/// This is the inverse of UnwrapErrunionPayload.
pub const WrapErrunionPayload = struct {
    /// Source value to wrap as the payload.
    src: Src,
    /// Result type (the error union type).
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create errorunion structure based on the result type
        // payload_gid is the GID of the payload entity
        // IMPORTANT: We SHARE the source entity (not copy) so that memory_safety
        // tracking affects the original allocation.
        const payload_gid: Gid = switch (self.src) {
            .inst => |src| blk: {
                const src_gid = state.results[src].refinement orelse
                    std.debug.panic("wrap_errunion_payload: source inst {d} has no refinement", .{src});
                break :blk try state.refinements.valueCopy(src_gid);
            },
            .interned => |interned| blk: {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                    break :blk try state.refinements.valueCopy(global_gid);
                } else {
                    // Not tracked - create from type with interned memory_safety
                    const ref = try typeToRefinement(interned.ty, state.refinements);
                    const gid = try state.refinements.appendEntity(ref);
                    splatInitInternedValue(state.refinements, gid, interned.ty);
                    break :blk gid;
                }
            },
            .fnptr => |choices| blk: {
                // Create fnptr refinement with choices - need to copy for ownership
                const owned_choices = try state.ctx.allocator.dupe(FnInterpreter, choices);
                const fnptr_gid = try state.refinements.appendEntity(.{ .fnptr = .{
                    .choices = owned_choices,
                } });
                // Initialize analytes (fnptrs are interned)
                splatInitInterned(state.refinements, fnptr_gid);
                break :blk fnptr_gid;
            },
        };

        // Create the errorunion that points to the payload
        const errunion_gid = try state.refinements.appendEntity(.{ .errorunion = .{
            .to = payload_gid,
        } });

        state.results[index].refinement = errunion_gid;
        try splat(.wrap_errunion_payload, state, index, self);
    }
};

/// WrapOptional takes a payload value and wraps it in an optional.
/// This is the inverse of OptionalPayload.
pub const WrapOptional = struct {
    /// Source value to wrap as the optional payload.
    src: Src,
    /// Result type (the optional type).
    ty: Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get payload GID from source
        // IMPORTANT: We SHARE the source entity (not copy) so that memory_safety
        // tracking affects the original allocation.
        const payload_gid: Gid = switch (self.src) {
            .inst => |src| blk: {
                const src_gid = state.results[src].refinement orelse
                    std.debug.panic("wrap_optional: source inst {d} has no refinement", .{src});
                break :blk try state.refinements.valueCopy(src_gid);
            },
            .interned => |interned| blk: {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |global_gid| {
                    break :blk try state.refinements.valueCopy(global_gid);
                } else {
                    // Not tracked - create from type with interned memory_safety
                    const ref = try typeToRefinement(interned.ty, state.refinements);
                    const gid = try state.refinements.appendEntity(ref);
                    splatInitInternedValue(state.refinements, gid, interned.ty);
                    break :blk gid;
                }
            },
            .fnptr => |choices| blk: {
                const owned_choices = try state.ctx.allocator.dupe(FnInterpreter, choices);
                const fnptr_gid = try state.refinements.appendEntity(.{ .fnptr = .{
                    .choices = owned_choices,
                } });
                // fnptrs are interned
                splatInitInterned(state.refinements, fnptr_gid);
                break :blk fnptr_gid;
            },
        };

        // Create the optional that points to the payload (non-null case)
        const optional_gid = try state.refinements.appendEntity(.{ .optional = .{
            .to = payload_gid,
        } });

        state.results[index].refinement = optional_gid;
        try splat(.wrap_optional, state, index, self);
    }
};

/// Entity operation: CREATE-PTR
/// Makes an optional non-null and returns a pointer to its payload.
///
/// This is used to build up a struct in an optional, such as `return .{ ... };` in a function that returns `?S`.
pub const OptionalPayloadPtrSet = struct {
    /// Pointer to the optional
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const refinements = state.refinements;
        const ptr_gid = try Inst.srcToGid(state, self.src);
        switch (refinements.at(ptr_gid).*) {
            .pointer => |p| {
                const optional = &refinements.at(p.info.to).optional;
                optional.checked_null = false;
                const payload_gid = optional.to;
                _ = try Inst.clobberInst(refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = payload_gid } } });
            },
            .pointer_union => |p| {
                const members = try refinements.list.allocator.dupe(Refinement.PointerInfo, p.members);
                for (members) |*member| member.* = .{ .to = refinements.at(member.to).optional.to };
                _ = try Inst.clobberInst(refinements, state.results, index, .{ .pointer_union = .{ .members = members } });
            },
            else => |t| std.debug.panic("optional_payload_ptr_set: expected a pointer, got {s}", .{@tagName(t)}),
        }
        try splat(.optional_payload_ptr_set, state, index, self);
    }
};

/// Entity operation: CREATE-PTR
/// Creates pointer to error union payload.
///
/// ErrunionPayloadPtrSet takes a pointer to an error union *(E!T) and returns
/// a pointer to the payload *T. This is used when initializing error unions.
pub const ErrunionPayloadPtrSet = struct {
    /// Index into results[] for the pointer to error union.
    ptr: ?usize,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const ptr_inst = self.ptr orelse {
            // No pointer - create unimplemented
            _ = try Inst.clobberInst(state.refinements, state.results, index, .unimplemented);
            return;
        };

        // Get the pointer to error union
        const ptr_gid = state.results[ptr_inst].refinement orelse
            std.debug.panic("errunion_payload_ptr_set: ptr inst {d} has no refinement", .{ptr_inst});

        // Follow pointer to get error union
        const ptr_ref = state.refinements.at(ptr_gid).*;
        const errunion_gid = ptr_ref.pointer.info.to;
        const errunion_ref = state.refinements.at(errunion_gid).*;

        // Get payload GID from error union
        const payload_gid = errunion_ref.errorunion.to;

        // Create a new pointer that points to the payload
        // Analysis modules will set appropriate analyte state via splat
        const new_ptr_gid = try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
            .to = payload_gid,
        } } });

        state.results[index].refinement = new_ptr_gid;
        try splat(.errunion_payload_ptr_set, state, index, self);
    }
};

/// Unary operation - takes a single source operand, produces scalar result
pub fn UnOp(comptime instr: anytype) type {
    return struct {
        src: Src,
        /// Only set for `not`, which also negates the bits of integers
        is_bool: bool = false,

        pub fn apply(self: @This(), state: State, index: usize) !void {
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
            // Unary operations produce defined results (the operation executed)
            try splat(instr, state, index, self);
        }
    };
}

/// Reduce operation - reduces a vector to a scalar value
/// In our system vectors are scalars, so this is like a UnOp
pub const Reduce = struct {
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
        try splat(.reduce, state, index, self);
    }
};

/// Select operation - vector select (ternary: mask, a, b)
/// In our system vectors are scalars
pub const Select = struct {
    mask: Src,
    a: Src,
    b: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
        try splat(.select, state, index, self);
    }
};

/// Memory copy operation - copies from src to dest
/// Should propagate undefined state from source to destination
pub const Memcpy = struct {
    dest: Src,
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Which element is copied where depends on lengths that aren't known here
        for ([_]Src{ self.dest, self.src }) |operand| {
            const gid = switch (operand) {
                .inst => |inst| state.results[inst].refinement orelse continue, // not tracked
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse continue, // a constant
                .fnptr => continue, // not an array
            };
            collapsePointedToArrays(state.refinements, gid);
        }
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        try splat(.memcpy, state, index, self);
    }
};

/// Memory set operation - sets memory to a value
/// Should mark destination as defined
pub const Memset = struct {
    dest: Src,
    value: Src,
    /// `@memset(buffer, undefined)`
    is_undef: bool = false,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Only a part of the elements can be set
        if (self.dest == .inst) if (state.results[self.dest.inst].refinement) |gid| {
            for (pointerInfos(state.refinements, gid)) |info| {
                if (longerArray(state.refinements, info)) |array_gid| collapseArray(state.refinements, array_gid);
            }
        };
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        try splat(.memset, state, index, self);
    }
};

/// Memory move operation - moves from src to dest (overlapping allowed)
/// Should propagate undefined state from source to destination
pub const Memmove = struct {
    dest: Src,
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Which element is copied where depends on lengths that aren't known here
        for ([_]Src{ self.dest, self.src }) |operand| {
            const gid = switch (operand) {
                .inst => |inst| state.results[inst].refinement orelse continue, // not tracked
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse continue, // a constant
                .fnptr => continue, // not an array
            };
            collapsePointedToArrays(state.refinements, gid);
        }
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        try splat(.memmove, state, index, self);
    }
};

/// NullCheck creates a null check struct (is_non_null, is_null, is_non_null_ptr, is_null_ptr).
/// These all have a src field and produce a boolean scalar result.
pub fn NullCheck(comptime instr: anytype) type {
    return struct {
        /// Source optional (or pointer to optional) being checked.
        src: Src,

        pub fn apply(self: @This(), state: State, index: usize) !void {
            // Result is a boolean scalar (the result of the null check)
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
            // Null checks produce defined results (the check executed)
            try splat(instr, state, index, self);
        }
    };
}

/// Overflow operations (add_with_overflow, sub_with_overflow, etc.) return a
/// struct { result: T, overflow: u1 }. We create a two-field struct with both
/// fields as scalars. The Undefined analysis marks them as defined via splat.
pub fn OverflowOp(comptime instr: anytype) type {
    return struct {
        lhs: Src,
        rhs: Src,
        /// Null for vectors
        int: ?core.IntType = null,

        pub fn apply(self: @This(), state: State, index: usize) !void {
            const allocator = state.refinements.list.allocator;

            // Create two scalar fields (result and overflow flag)
            const field0_gid = try state.refinements.appendEntity(.{ .scalar = .{} });
            const field1_gid = try state.refinements.appendEntity(.{ .scalar = .{} });

            // Initialize fields as defined (overflow ops always produce defined results)

            // clobberInst takes ownership of fields slice
            const fields = allocator.alloc(Gid, 2) catch @panic("out of memory");
            fields[0] = field0_gid;
            fields[1] = field1_gid;

            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .@"struct" = .{ .fields = fields, .type_id = 0 } });
            try splat(instr, state, index, self);
        }
    };
}

pub fn Unimplemented(comptime opts: anytype) type {
    const known_void = if (@hasField(@TypeOf(opts), "void")) opts.void else false;
    return struct {
        pub fn apply(self: @This(), state: State, index: usize) !void {
            _ = self;
            if (known_void) {
                _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
            } else {
                _ = try Inst.clobberInst(state.refinements, state.results, index, .unimplemented);
            }
        }
    };
}

/// Unreach marks the current path as unreachable (noreturn).
pub const Unreach = struct {
    pub fn apply(_: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .noreturn);
    }
};

// Null check types - use NullCheck helper for common pattern
pub const IsNonNull = NullCheck(.is_non_null);
pub const IsNull = NullCheck(.is_null);
pub const IsNonNullPtr = NullCheck(.is_non_null_ptr);
pub const IsNullPtr = NullCheck(.is_null_ptr);

/// IsNonErr checks if an errorunion is not an error.
/// Used by memory_safety to detect error paths for allocation-derived errorunions.
pub const IsNonErr = struct {
    /// Source errorunion being checked.
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Result is a boolean scalar (the result of the error check)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
        // The result is defined (the error check executed)
        try splat(.is_non_err, state, index, self);
    }
};

/// Union tag check info - set when condition is a union tag comparison (get_union_tag + cmp_eq)
pub const UnionTagCheck = struct {
    union_inst: usize, // instruction index that holds the union
    field_index: u32, // the variant field being checked
    field_type: ?Type = null, // real type of the variant payload, when known
};

/// CondBr is emitted at the start of each branch to trigger null_safety refinement.
/// The handler searches for optionals whose .unknown.inst matches condition_idx
/// and updates them to .non_null or .null based on the branch.
pub const CondBr = struct {
    /// true for true branch, false for false branch
    branch: bool,
    /// Instruction index that produced the condition (e.g., is_non_null).
    /// Null when condition comes from a comptime value.
    condition_idx: ?usize,
    /// If the condition is a union tag comparison, this contains the union and variant info.
    /// Used by variant_safety to know which variant is active in the true branch.
    union_tag: ?UnionTagCheck = null,
    /// The slice, or the variable with it, that has no elements in this branch: `if (slice.len == 0)`.
    empty_slice: ?usize = null,
    /// The condition is the result of this call or block, or its opposite.
    checked_result: ?CheckedResult = null,

    pub const CheckedResult = struct {
        inst: usize,
        /// What the result is if this branch runs
        returned: bool,
    };

    /// `index` is 0 at the start of a branch function. The safety check of `.?` has no
    /// branch functions and applies this at its own index.
    pub fn apply(self: @This(), state: State, index: usize) !void {
        const ctx = state.ctx;
        if (index == 0) state.refinements.ended_block = null; // that was before this branch
        const is_chosen = ctx.branch_is_chosen;
        ctx.branch_is_chosen = false;
        const known_before = ctx.known_branches;
        try splat(.cond_br, state, index, self); // the analyses count what they know
        if (index == 0 and !is_chosen and ctx.known_branches == known_before) ctx.unknown_branches += 1;
    }
};

/// Tag injected at the start of each switch case body.
/// Similar to CondBr but for switch cases - identifies which case this is.
pub const SwitchBr = struct {
    /// Which case this is (0-indexed). The else case is the last index.
    case_index: usize,
    /// Total number of cases including else (for analysis context).
    num_cases: usize,
    /// If switching on a union tag, this contains the union and variant info.
    /// Used by variant_safety to know which variant is active in this case.
    union_tag: ?UnionTagCheck = null,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = index;
        state.refinements.ended_block = null; // that was before this case
        try splat(.switch_br, state, 0, self);
    }
};

/// Tag injected at the start of each loop_switch_br case body.
/// Similar to SwitchBr but for labeled switches that support continue :state.
pub const LoopSwitchBr = struct {
    /// Which case this is (0-indexed). The else case is the last index.
    case_index: usize,
    /// Total number of cases including else (for analysis context).
    num_cases: usize,
    /// The instruction index of the loop_switch_br this case belongs to.
    loop_switch_inst: usize,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = index;
        try splat(.loop_switch_br, state, 0, self);
    }
};

/// SwitchDispatch transfers control to another case of a loop_switch_br.
/// Similar to Repeat but for loop_switch - continues to a specified case.
/// Result type is always noreturn.
pub const SwitchDispatch = struct {
    /// The loop_switch_br instruction this dispatch belongs to.
    loop_switch_inst: usize,
    /// The target case index to dispatch to.
    target_case: usize,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Switch dispatch is noreturn (control transfers to another case)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .noreturn = {} });
        // Signal which case we're dispatching to
        if (state.dispatch_target) |target_ptr| {
            target_ptr.* = self.target_case;
        }
        try splat(.switch_dispatch, state, index, self);
    }
};

/// Noop tag for unreferenced instructions with garbage data.
/// These instructions exist in the AIR array but are not in any body.
pub const Noop = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        _ = state;
        _ = index;
        // Do nothing - placeholder for unreferenced instructions
    }
};

/// Entity operation: UNIMPLEMENTED
/// RetAddr produces the return address - metadata for stack traces.
/// Unlikely to be needed: we compile without debug symbols and don't touch debug functions.
pub const RetAddr = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        _ = try Inst.clobberInst(state.refinements, state.results, index, .unimplemented);
    }
};

/// Entity operation: CREATE
/// AggregateInit creates a struct/array/tuple from element values.
/// The created aggregate incorporates analysis state from source elements.
pub const AggregateInit = struct {
    ty: Type,
    /// Source elements for each field/element of the aggregate.
    /// For structs: elements[i] is the source for field i.
    /// For arrays/regions: elements[0] is used for all elements (uniform model).
    elements: []const Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const refinement = try typeToRefinement(self.ty, state.refinements);
        const new_gid = try Inst.clobberInst(state.refinements, state.results, index, refinement);
        splatInit(state.refinements, new_gid, state.ctx, .runtime);
        try preserveTrackedInternedAggregateFields(state, new_gid, self);
        // Dispatch to analysis modules to incorporate source element state
        try splat(.aggregate_init, state, index, self);
        incorporateRuntimeFieldReferences(state, new_gid, self);
    }

    fn incorporateRuntimeFieldReferences(state: State, aggregate_gid: Gid, self: @This()) void {
        const aggregate_ref = state.refinements.at(aggregate_gid);
        if (aggregate_ref.* != .@"struct") return;

        for (aggregate_ref.@"struct".fields, 0..) |field_gid, i| {
            if (i >= self.elements.len) break;
            const src_gid = switch (self.elements[i]) {
                .inst => |inst| state.results[inst].refinement orelse continue,
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse continue,
                .fnptr => continue,
            };
            updateFieldReferences(state.refinements, field_gid, src_gid);
        }
    }

    fn preserveTrackedInternedAggregateFields(state: State, aggregate_gid: Gid, self: @This()) !void {
        const aggregate_ref = state.refinements.at(aggregate_gid);
        if (aggregate_ref.* != .@"struct") return;

        const fields = aggregate_ref.@"struct".fields;
        for (fields, 0..) |field_gid, i| {
            if (i >= self.elements.len) break;
            const field_ref = state.refinements.at(field_gid);
            if (field_ref.* != .allocator) continue;

            const interned = switch (self.elements[i]) {
                .interned => |interned| interned,
                else => continue,
            };
            const global_ptr_gid = state.refinements.getGlobal(interned.ip_idx) orelse continue;
            const global_ptr = state.refinements.at(global_ptr_gid);
            if (global_ptr.* != .pointer) continue;
            const global_value = state.refinements.at(global_ptr.pointer.info.to).*;
            if (global_value != .allocator) continue;
            try Refinement.clobber_structured_idx(field_gid, state.refinements, global_value, state.refinements);
        }
    }
};

/// Entity operation: UNIMPLEMENTED
/// StackTraceFrames produces stack trace metadata.
/// Unlikely to be needed: we compile without debug symbols and don't touch debug functions.
pub const StackTraceFrames = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        _ = try Inst.clobberInst(state.refinements, state.results, index, .unimplemented);
    }
};

/// Entity operation: NO-OP
/// Void produces void result for operations that don't return a value.
/// Used for memset_safe, dbg_empty_stmt, noop_debug.
pub const Void = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
    }
};

/// Atomic operation that writes memory. The payload doesn't say which, so
/// analyses can only drop what they know about memory it may have written.
pub const AtomicWrite = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
        inline for (Analyte.analyses) |Analysis| {
            if (@hasDecl(Analysis, "atomic_write")) Analysis.atomic_write(state);
        }
    }
};

/// Entity operation: CREATE
/// WrapErrunionErr wraps an error value into an error union.
/// Creates an errorunion in the error state (no valid payload).
pub const WrapErrunionErr = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create a placeholder payload entity - it won't be accessed since
        // the errorunion is in the error state. We still need a valid GID
        // for the .to field since the errorunion structure requires it.
        // Use .unimplemented since accessing this would be a bug.
        const payload_gid = try state.refinements.appendEntity(.unimplemented);

        // Create the errorunion pointing to the placeholder payload
        const errunion_gid = try state.refinements.appendEntity(.{ .errorunion = .{
            .to = payload_gid,
        } });

        state.results[index].refinement = errunion_gid;
        try splat(.wrap_errunion_err, state, index, self);
    }
};

/// Entity operation: UNIMPLEMENTED
/// Slice creates a slice (ptr + len) from an array or pointer.
/// TODO: Needs codegen support to get element type from ty_op.ty.
/// Slice operation - creates a slice from a pointer with bounds.
/// Result is a pointer to region (slice type).
pub const Slice = struct {
    /// The result type (slice type)
    ty: Type = .{ .unimplemented = {} },
    /// Source pointer operand - the slice should use the SAME region as this pointer
    ptr: Src = .{ .interned = .{ .ip_idx = 0, .ty = .{ .unimplemented = {} } } },

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get the source pointer's region
        const ptr_gid: ?Gid = switch (self.ptr) {
            .inst => |idx| state.results[idx].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null, // Function pointers don't have regions
        };

        if (ptr_gid) |src_ptr_gid| {
            const src_ptr_ref = state.refinements.at(src_ptr_gid);
            const copied = switch (src_ptr_ref.*) {
                .pointer => |pointer| blk: {
                    _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{
                        .to = pointer.info.to,
                        .raw_bytes = pointer.info.raw_bytes,
                        .empty = pointer.info.empty,
                    } } });
                    break :blk true;
                },
                .pointer_union => |pointer_union| blk: {
                    const members = try state.refinements.list.allocator.alloc(Refinements.Refinement.PointerInfo, pointer_union.members.len);
                    errdefer state.refinements.list.allocator.free(members);
                    @memcpy(members, pointer_union.members);
                    for (members) |*member| {
                        member.len = null; // the result has another length
                        member.whole = false;
                    }
                    _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer_union = .{
                        .analyte = try pointer_union.analyte.copy(state.refinements.list.allocator),
                        .members = members,
                    } });
                    break :blk true;
                },
                else => false,
            };
            if (copied) {
                try splat(.slice, state, index, self);
                return;
            }
        }

        // Fallback: create new refinement from type (for cases without source ptr)
        const refinement = try typeToRefinement(self.ty, state.refinements);
        const new_gid = try Inst.clobberInst(state.refinements, state.results, index, refinement);
        splatInit(state.refinements, new_gid, state.ctx, .runtime);
        try splat(.slice, state, index, self);
    }
};

/// Entity operation: CREATE
/// DbgInlineBlock represents an inlined function call that produces a value.
/// Like Block, the actual value is passed via br instructions.
/// We create a void refinement initially; br will overwrite with the actual value.
pub const DbgInlineBlock = struct {
    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = self;
        // Create void refinement initially - br will overwrite with actual value
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);
    }
};

/// Entity operation: MODIFY
/// Modifies the union entity to activate the specified field.
///
/// SetUnionTag sets the active tag on a union without setting the payload.
/// This marks the specified field as active (undefined) and all others as inactive.
pub const SetUnionTag = struct {
    ptr: Src, // union pointer - instruction or global
    field_index: ?usize, // which field is being activated
    ty: Type, // type of the activated field

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Result is void (no new entity created)
        _ = try Inst.clobberInst(state.refinements, state.results, index, .void);

        // Get the union pointer's refinement based on source type
        const ptr_eidx: Gid = switch (self.ptr) {
            .inst => |inst| state.results[inst].refinement.?,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return, // comptime constant - no tracking needed
        };

        // Follow the pointer to get the union refinement
        const field_idx = self.field_index.?;
        const union_eidx = state.refinements.at(ptr_eidx).pointer.info.to;

        // Deactivate all fields
        const fields = state.refinements.at(union_eidx).@"union".fields;
        for (fields) |*field| field.* = null;

        // Create a fresh entity with the correct type for the active field
        // NOTE: typeToRefinement and appendEntity may reallocate the refinements list,
        // so we must re-fetch the fields pointer AFTER these calls
        const field_ref = try typeToRefinement(self.ty, state.refinements);
        const new_field_eidx = try state.refinements.appendEntity(field_ref);
        splatInit(state.refinements, new_field_eidx, state.ctx, .runtime);

        // Re-fetch fields pointer after potential reallocation
        state.refinements.at(union_eidx).@"union".fields[field_idx] = new_field_eidx;

        try splat(.set_union_tag, state, index, self);
    }
};

/// GetUnionTag gets the active tag from a union.
/// Produces a scalar result (the tag value).
pub const GetUnionTag = struct {
    operand: ?usize, // the union instruction we're getting the tag from

    pub fn apply(self: @This(), state: State, index: usize) !void {
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
        // The result is defined (we read the tag value)
        try splat(.get_union_tag, state, index, self);
    }
};

/// Entity operation: CREATE-SEMIDEEP
/// Creates new union entity via value copy from operand.
///
/// UnionInit initializes a union with one active field.
/// Only the specified field gets a real entity; others are null (inactive).
pub const UnionInit = struct {
    field_index: usize,
    init: Src,
    ty: Type,
    type_id: u32,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create union refinement from type info
        const union_type = self.ty.@"union";
        const allocator = state.refinements.list.allocator;

        // Union fields use ?Gid - null means inactive, some means active
        const fields = allocator.alloc(?Gid, union_type.variants.len) catch @panic("out of memory");

        for (union_type.variants, 0..) |_, i| {
            if (i == self.field_index) {
                // Active field - create entity from init value
                switch (self.init) {
                    .inst => |src| {
                        const src_gid = state.results[src].refinement orelse
                            std.debug.panic("union_init: source inst {d} has no refinement", .{src});
                        fields[i] = try state.refinements.valueCopy(src_gid);
                    },
                    .interned => |interned| {
                        // Try to look up as tracked global first
                        if (state.refinements.getGlobal(interned.ip_idx)) |gid| {
                            fields[i] = try state.refinements.valueCopy(gid);
                        } else {
                            // Not tracked - comptime value, create entity from type
                            const field_ref = try typeToRefinement(interned.ty, state.refinements);
                            const new_gid = try state.refinements.appendEntity(field_ref);
                            splatInitInternedValue(state.refinements, new_gid, interned.ty);
                            fields[i] = new_gid;
                        }
                    },
                    .fnptr => |choices| {
                        // Function pointer - create fnptr entity with choices (deep copy)
                        const owned_choices = try state.ctx.allocator.dupe(FnInterpreter, choices);
                        const fnptr_gid = try state.refinements.appendEntity(.{ .fnptr = .{
                            .choices = owned_choices,
                        } });
                        // Initialize analytes (fnptrs are always defined)
                        fields[i] = fnptr_gid;
                    },
                }
            } else {
                // Inactive field
                fields[i] = null;
            }
        }

        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .@"union" = .{ .fields = fields, .type_id = self.type_id } });
        try splat(.union_init, state, index, self);
    }
};

/// Which element of an array an instruction accesses.
pub const ElementIndex = union(enum) {
    /// Known at compile time
    constant: usize,
    /// The counter of this loop. Run 0 uses element 0. If the loop isn't run a fixed number of
    /// times, because the length of a slice is unknown, this is the same as `unknown`.
    sweep: usize,
    unknown,

    pub fn resolve(self: @This(), refinements: *const Refinements) ElementIndex {
        if (self != .sweep) return self;
        if (!refinements.isCounted(self.sweep)) return .unknown;
        return .{ .constant = refinements.currentRun(self.sweep) };
    }

    /// The field for this element, if it can only be that one.
    pub fn fieldOf(self: @This(), array: Refinement.Struct) ?Gid {
        const fields = array.fields;
        if (fields.len == 1) return fields[0];
        // Only a run that visits all the other elements can use the field that stands for them
        if (array.is_sample and self == .constant and self.constant == Refinements.rest_run) return fields[fields.len - 1];
        const own_fields = if (array.is_sample) fields.len - 1 else fields.len;
        return switch (self) {
            // The sentinel comes after the last element
            .constant => |i| if (i < own_fields) fields[i] else null,
            .sweep => @panic("the index has to be resolved first"),
            .unknown => null,
        };
    }
};

/// Which of the values of a slice an element can come from: not from an empty one, unless all of them are.
fn firstWithElements(members: []const Refinement.PointerInfo) usize {
    return for (members, 0..) |member, i| {
        if (!member.empty) break i;
    } else 0;
}

/// Entity operation: TRANSFER (from region's uniform element)
/// ArrayElemVal extracts a value from an array/region at a given index.
/// With uniform regions, all indices share the same element entity.
pub const ArrayElemVal = struct {
    /// Base containing the array/region or slice
    base: Src,
    /// Only matters if the elements are tracked separately
    index: ElementIndex = .unknown,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const base_ref: ?Gid = switch (self.base) {
            .inst => |idx| state.results[idx].refinement,
            .interned => |interned| blk: {
                // Try to look up as tracked global first
                if (state.refinements.getGlobal(interned.ip_idx)) |gid| {
                    break :blk gid;
                }
                // Not tracked - comptime constant array, create element from the
                // region-multiplicity value or pointer pointee type.
                const element_type = switch (interned.ty) {
                    .pointer => |inner| blk_elem: {
                        if (typeMultiplicity(inner.to.*) != .region) @panic("ArrayElemVal: interned pointer must point to region");
                        break :blk_elem inner.to.*;
                    },
                    else => blk_elem: {
                        if (typeMultiplicity(interned.ty) != .region) @panic("ArrayElemVal: interned type must be region or pointer to region");
                        break :blk_elem interned.ty;
                    },
                };
                // Elements of a tracked array have a type of their own, which can be an array again
                const value_type = if (element_type == .array) element_type.array.to.* else element_type;
                const element_ref = try typeToRefinement(value_type, state.refinements);
                const element_gid = try state.refinements.appendEntity(element_ref);
                if (element_type != .array) state.refinements.at(element_gid).setMultiplicity(.single);
                // Comptime values have interned memory_safety
                splatInitInternedValue(state.refinements, element_gid, value_type);
                state.results[index].refinement = element_gid;
                try splat(.array_elem_val, state, index, self);
                return;
            },
            .fnptr => {
                // Function pointer - fnptrs are interned
                const new_gid = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
                splatInitInterned(state.refinements, new_gid);
                try splat(.array_elem_val, state, index, self);
                return;
            },
        };

        const effective_base_ref = base_ref orelse {
            // No refinement - create scalar and mark defined
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
            try splat(.array_elem_val, state, index, self);
            return;
        };

        const base_refinement = state.refinements.at(effective_base_ref).*;
        const array_gid: ?Gid = switch (base_refinement) {
            .@"struct" => |s| if (s.is_array) effective_base_ref else null,
            .pointer => |p| if (base_refinement.getMultiplicity() == .region) null else pointedToArray(state.refinements, p.info),
            .pointer_union => |p| if (p.members.len == 0) null else pointedToArray(state.refinements, p.members[firstWithElements(p.members)]),
            else => null,
        };
        if (array_gid) |gid| {
            const fields = state.refinements.at(gid).@"struct".fields;
            if (fields.len == 0) @panic("ArrayElemVal: array has no elements");
            const element_index = self.index.resolve(state.refinements);
            const element_gid = element_index.fieldOf(state.refinements.at(gid).@"struct");
            const new_gid = try state.refinements.valueCopy(element_gid orelse fields[0]);
            if (element_gid == null) {
                for (fields[1..]) |field_gid| absorbValue(state.refinements, new_gid, field_gid);
            }
            // The base can be one of several arrays
            if (base_refinement == .pointer_union) for (base_refinement.pointer_union.members) |member| {
                if (member.empty or member.to == gid) continue; // has no elements, or is used already
                const member_gid = pointedToArray(state.refinements, member) orelse {
                    // All elements of this memory are the entity itself
                    absorbValue(state.refinements, new_gid, member.to);
                    continue;
                };
                const member_array = state.refinements.at(member_gid).@"struct";
                if (element_index.fieldOf(member_array)) |field_gid| {
                    absorbValue(state.refinements, new_gid, field_gid);
                } else for (member_array.fields) |field_gid| absorbValue(state.refinements, new_gid, field_gid);
            };
            state.results[index].refinement = new_gid;
            try splat(.array_elem_val, state, index, self);
            return;
        }
        switch (base_refinement) {
            .pointer => |p| {
                const new_gid = if (base_refinement.getMultiplicity() == .region) blk: {
                    break :blk try state.refinements.valueCopy(effective_base_ref);
                } else blk: {
                    if (!base_refinement.hasRegionAccess(state.refinements)) @panic("ArrayElemVal: expected pointer to region");
                    break :blk try state.refinements.valueCopy(p.info.to);
                };
                state.refinements.at(new_gid).setMultiplicity(.single);
                state.results[index].refinement = new_gid;
            },
            .pointer_union => |p| {
                if (!base_refinement.hasRegionAccess(state.refinements)) @panic("ArrayElemVal: expected pointer union to regions");
                if (p.members.len == 0) @panic("ArrayElemVal: empty pointer union");
                const first = firstWithElements(p.members);
                const new_gid = try state.refinements.valueCopy(p.members[first].to);
                state.refinements.at(new_gid).setMultiplicity(.single);
                for (p.members[first + 1 ..]) |member| {
                    if (member.empty) continue; // has no elements
                    if (pointedToArray(state.refinements, member)) |gid| {
                        for (state.refinements.at(gid).@"struct".fields) |field_gid| absorbValue(state.refinements, new_gid, field_gid);
                    } else absorbValue(state.refinements, new_gid, member.to);
                }
                state.results[index].refinement = new_gid;
            },
            else => {
                if (base_refinement.getMultiplicity() != .region) @panic("ArrayElemVal: expected region");
                const new_gid = try state.refinements.valueCopy(effective_base_ref);
                state.refinements.at(new_gid).setMultiplicity(.single);
                state.results[index].refinement = new_gid;
            },
        }
        try splat(.array_elem_val, state, index, self);
    }
};

/// Pointer arithmetic (ptr_add, ptr_sub).
/// Creates a fresh pointer value to the same region as the source pointer.
pub fn PtrArith(comptime instr: anytype) type {
    return struct {
        /// Source pointer
        ptr: Src,
        /// True when codegen proved the arithmetic offset is comptime zero.
        offset_is_zero: bool = false,

        pub fn apply(self: @This(), state: State, index: usize) !void {
            const base_gid: ?Gid = switch (self.ptr) {
                .inst => |idx| state.results[idx].refinement,
                .interned, .fnptr => try Inst.srcToGid(state, self.ptr),
            };
            if (base_gid) |src_gid| {
                const src_ref = state.refinements.at(src_gid);
                if (src_ref.* != .pointer and src_ref.* != .pointer_union) {
                    try state.ctx.meta.print(state.ctx.writer, "pointer arithmetic on non-region pointer in ", .{});
                    return error.PtrArithmeticOnNonRegion;
                }
                if (!src_ref.hasRegionAccess(state.refinements)) {
                    try state.ctx.meta.print(state.ctx.writer, "pointer arithmetic on non-region pointer in ", .{});
                    return error.PtrArithmeticOnNonRegion;
                }
                // An index into the result counts from another element
                if (!self.offset_is_zero) collapsePointedToArrays(state.refinements, src_gid);
                const new_ptr_gid = switch (src_ref.*) {
                    .pointer => |pointer| try state.refinements.appendEntity(.{ .pointer = .{ .info = .{
                        .to = pointer.info.to,
                        .raw_bytes = pointer.info.raw_bytes,
                        .empty = pointer.info.empty,
                    } } }),
                    .pointer_union => |pointer_union| blk: {
                        const members = try state.refinements.list.allocator.alloc(Refinements.Refinement.PointerInfo, pointer_union.members.len);
                        errdefer state.refinements.list.allocator.free(members);
                        @memcpy(members, pointer_union.members);
                        for (members) |*member| {
                            member.len = null; // the result has another length
                            member.whole = false;
                        }
                        break :blk try state.refinements.appendEntity(.{ .pointer_union = .{
                            .analyte = try pointer_union.analyte.copy(state.refinements.list.allocator),
                            .members = members,
                        } });
                    },
                    else => unreachable,
                };
                state.results[index].refinement = new_ptr_gid;
            }
            try splat(instr, state, index, self);
        }
    };
}

pub const PtrAdd = PtrArith(.ptr_add);
pub const PtrSub = PtrArith(.ptr_sub);

/// Convert array/many-pointer to slice.
/// Creates a fresh slice pointer value to the same region as the source pointer.
pub const ArrayToSlice = struct {
    /// Source (array or many-pointer)
    source: Src,
    /// The source is the address of a variable, not of a part of it.
    is_whole: bool = false,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const base_gid: ?Gid = switch (self.source) {
            .inst => |idx| state.results[idx].refinement,
            .interned, .fnptr => try Inst.srcToGid(state, self.source),
        };
        if (base_gid) |src_gid| {
            const src_ref = state.refinements.at(src_gid);
            const new_ref: Refinement = switch (src_ref.*) {
                .pointer => |p| .{ .pointer = .{ .info = .{
                    .to = p.info.to,
                    .raw_bytes = p.info.raw_bytes,
                    .empty = p.info.empty,
                    .whole = self.is_whole,
                } } },
                .pointer_union => |p| .{ .pointer_union = .{
                    .members = try state.refinements.list.allocator.dupe(Refinement.PointerInfo, p.members),
                } },
                // Codegen sets the length with `Inst.setSliceLength`
                else => @panic("ArrayToSlice: expected pointer source"),
            };
            const new_ptr_gid = try state.refinements.appendEntity(new_ref);
            state.results[index].refinement = new_ptr_gid;
        } else {
            // Source has no refinement - create fresh
            const region_gid = try state.refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = region_gid } } });
        }
        try splat(.array_to_slice, state, index, self);
    }
};

/// Extract pointer from slice.
/// For a slice (pointer → region → element), returns the pointer→region part.
/// This preserves memory safety tracking including is_slice flag.
pub const SlicePtr = struct {
    /// Source slice instruction index (null for interned/comptime slices)
    slice: ?usize,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        const slice_idx = self.slice orelse {
            // Interned slice (e.g., string literal) - create fresh pointer→region
            // No memory_safety needed - these are static data, not heap allocations
            const region_gid = try state.refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region } });
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = region_gid } } });
            try splat(.slice_ptr, state, index, self);
            return;
        };

        // Runtime slice - must have refinement
        const slice_gid = state.results[slice_idx].refinement orelse
            @panic("slice_ptr: slice instruction has no refinement");

        const slice_ref = state.refinements.at(slice_gid);
        switch (slice_ref.*) {
            .pointer => |pointer| _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{
                .to = pointer.info.to,
                .raw_bytes = pointer.info.raw_bytes,
                .empty = pointer.info.empty,
            } } }),
            .pointer_union => |pointer_union| blk: {
                const members = try state.refinements.list.allocator.alloc(Refinements.Refinement.PointerInfo, pointer_union.members.len);
                errdefer state.refinements.list.allocator.free(members);
                @memcpy(members, pointer_union.members);
                for (members) |*member| {
                    member.len = null; // the result has another length
                    member.whole = false;
                }
                _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer_union = .{
                    .analyte = try pointer_union.analyte.copy(state.refinements.list.allocator),
                    .members = members,
                } });
                break :blk;
            },
            else => @panic("slice_ptr: expected pointer refinement for slice"),
        }
        try splat(.slice_ptr, state, index, self);
    }
};

/// Get a pointer to an array/region element.
/// For uniform regions, returns a pointer to the shared element entity.
pub const PtrElemPtr = struct {
    /// Base containing the pointer to array/region
    base: Src,
    /// Only matters if the elements are tracked separately
    index: ElementIndex = .unknown,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // A tracked global, a constant, or an instruction that made the pointer or slice
        const base_ref = try Inst.srcToGid(state, self.base);

        // base is the slice value: pointer → region → element
        const base_refinement = state.refinements.at(base_ref).*;
        // Slice is pointer → region
        if (!base_refinement.hasRegionAccess(state.refinements)) @panic("ptr_elem_ptr: expected pointer to region");
        const bases: []const Refinement.PointerInfo = switch (base_refinement) {
            .pointer => |*ptr| (&ptr.info)[0..1],
            .pointer_union => |ptr| ptr.members,
            else => @panic("ptr_elem_ptr: expected pointer base"),
        };
        const allocator = state.refinements.list.allocator;
        var elements: std.ArrayListUnmanaged(Refinement.PointerInfo) = .empty;
        defer elements.deinit(allocator);
        for (bases) |info| {
            const array_gid = pointedToArray(state.refinements, info) orelse {
                // All elements of this memory are the entity itself
                try elements.append(allocator, if (base_refinement == .pointer) .{ .to = info.to, .raw_bytes = info.raw_bytes } else blk: {
                    var element = info;
                    element.len = null; // that of the slice
                    break :blk element;
                });
                continue;
            };
            const array = state.refinements.at(array_gid).@"struct";
            if (array.fields.len == 0) @panic("ptr_elem_ptr: array has no elements");
            if (self.index.resolve(state.refinements).fieldOf(array)) |field_gid| {
                try elements.append(allocator, .{ .to = field_gid });
            } else if (!array.hasSeparateElements()) {
                try elements.append(allocator, .{ .to = array.fields[0] });
            } else {
                for (array.fields) |field_gid| try elements.append(allocator, .{ .to = field_gid });
            }
        }
        const result: Refinement = if (base_refinement == .pointer and elements.items.len == 1)
            .{ .pointer = .{ .info = elements.items[0] } }
        else
            .{ .pointer_union = .{ .members = try allocator.dupe(Refinement.PointerInfo, elements.items) } };
        _ = try Inst.clobberInst(state.refinements, state.results, index, result);
        try splat(.ptr_elem_ptr, state, index, self);
    }
};

pub const AnyTag = union(enum) {
    // Noop for unreferenced instructions
    noop: Noop,

    // Implemented tags
    alloc: Alloc,
    arg: Arg,
    bitcast: Bitcast,
    br: Br,
    dbg_stmt: DbgStmt,
    dbg_var_ptr: DbgVarPtr, // Names a pointer variable (for stack pointer tracking)
    dbg_var_val: DbgVarVal, // Names a value variable (for const bindings)
    dbg_arg_inline: DbgArgInline, // Names an inlined function argument (can be pointer or value)
    load: Load,
    optional_payload: OptionalPayload,
    optional_payload_ptr: OptionalPayloadPtr,
    field_parent_ptr: FieldParentPtr,
    hashmap_header: HashMapHeader,
    ret_safe: RetSafe,
    store: Store,
    unwrap_errunion_payload: UnwrapErrunionPayload,

    // Binary operations (bin_op) - two operands, scalar result
    bit_and: BinOp(.bit_and),
    bit_or: BinOp(.bit_or),
    xor: BinOp(.xor),
    bool_and: BinOp(.bool_and),
    bool_or: BinOp(.bool_or),
    cmp_eq: BinOp(.cmp_eq),
    cmp_neq: BinOp(.cmp_neq),
    cmp_gt: BinOp(.cmp_gt),
    cmp_gte: BinOp(.cmp_gte),
    cmp_lt: BinOp(.cmp_lt),
    cmp_lte: BinOp(.cmp_lte),
    min: BinOp(.min),
    max: BinOp(.max),
    add: BinOp(.add),
    sub: BinOp(.sub),
    mul: BinOp(.mul),
    div: BinOp(.div),
    mod: BinOp(.mod),
    rem: BinOp(.rem),
    shl: BinOp(.shl),
    shr: BinOp(.shr),

    // Unary operations (un_op/ty_op) - one operand, scalar result
    not: UnOp(.not),
    trunc: UnOp(.trunc),
    ctz: UnOp(.ctz),

    // Vector operations (vectors are scalars in our system)
    cmp_vector: BinOp(.cmp_vector), // Vector comparison
    reduce: Reduce, // Vector reduction to scalar
    select: Select, // Vector select (ternary: mask, a, b)

    // Unimplemented tags (no-op)
    add_with_overflow: OverflowOp(.add_with_overflow),
    aggregate_init: AggregateInit,
    array_to_slice: ArrayToSlice,
    block: Block,
    cond_br: CondBr,
    switch_br: SwitchBr,
    loop_switch_br: LoopSwitchBr,
    switch_dispatch: SwitchDispatch,
    loop: Loop,
    repeat: Repeat,
    dbg_empty_stmt: Void,
    dbg_inline_block: DbgInlineBlock,
    intcast: TransferOp,
    is_non_err: IsNonErr,
    is_non_null: IsNonNull,
    is_non_null_ptr: IsNonNullPtr,
    is_null: IsNull,
    is_null_ptr: IsNullPtr,
    noop_debug: Void,
    ptr_add: PtrAdd,
    ptr_sub: PtrSub,
    ret_addr: RetAddr,
    ret_load: RetLoad,
    ret_ptr: RetPtr,
    slice: Slice,
    slice_len: UnOp(.slice_len), // Get length of slice - produces scalar
    slice_ptr: SlicePtr, // Extract pointer from slice - produces pointer
    slice_elem_ptr: PtrElemPtr, // Slice element pointer - same as ptr_elem_ptr (uniform region)
    slice_elem_val: ArrayElemVal, // Slice element value - same as array_elem_val (uniform region)
    stack_trace_frames: StackTraceFrames,
    struct_field_ptr: StructFieldPtr,
    struct_field_val: StructFieldVal,
    array_elem_val: ArrayElemVal,
    ptr_elem_ptr: PtrElemPtr,
    sub_with_overflow: OverflowOp(.sub_with_overflow),
    mul_with_overflow: OverflowOp(.mul_with_overflow),
    @"try": UnwrapErrunionPayload, // try extracts payload from error union, same as unwrap_errunion_payload
    unreach: Unreach,
    unwrap_errunion_err: UnOp(.unwrap_errunion_err), // produces error scalar
    unwrap_errunion_payload_ptr: UnwrapErrunionPayloadPtr, // *(E!T) -> *T (pointer to payload)
    errunion_payload_ptr_set: ErrunionPayloadPtrSet, // *(E!T) -> *T
    wrap_errunion_err: WrapErrunionErr,
    wrap_errunion_payload: WrapErrunionPayload,

    // Union tags - variant safety tracks active variants and branch narrowing
    set_union_tag: SetUnionTag,
    get_union_tag: GetUnionTag,
    union_init: UnionInit,

    // Enum safety check - produces a bool scalar for cond_br
    is_named_enum_value: UnOp(.is_named_enum_value),

    // Memory operations
    memcpy: Memcpy, // Memory copy - propagates undefined from src to dest
    splat: TransferOp, // Vector splat - creates scalar result

    // Optional wrapper
    wrap_optional: WrapOptional,

    // =========================================================================
    // Missing AIR tags - implemented for completeness
    // =========================================================================

    // Pointer/slice operations
    ptr_elem_val: ArrayElemVal, // Same structure as array_elem_val
    ptr_slice_len_ptr: SliceFieldPtr, // Get pointer to slice length through pointer
    ptr_slice_ptr_ptr: SliceFieldPtr, // Get pointer to slice ptr through pointer

    // Error/optional operations
    is_err: UnOp(.is_err),
    is_err_ptr: UnOp(.is_err_ptr),
    is_non_err_ptr: UnOp(.is_non_err_ptr),
    error_set_has_value: UnOp(.error_set_has_value),
    optional_payload_ptr_set: OptionalPayloadPtrSet,
    unwrap_errunion_err_ptr: TransferOp,

    // Type conversions
    fpext: TransferOp,
    fptrunc: TransferOp,
    intcast_safe: TransferOp,
    int_from_float: TransferOp,
    int_from_float_optimized: TransferOp,
    int_from_float_safe: TransferOp,
    int_from_float_optimized_safe: TransferOp,
    float_from_int: TransferOp,
    addrspace_cast: TransferOp,

    // Math unary operations
    sqrt: UnOp(.sqrt),
    sin: UnOp(.sin),
    cos: UnOp(.cos),
    tan: UnOp(.tan),
    exp: UnOp(.exp),
    exp2: UnOp(.exp2),
    log: UnOp(.log),
    log2: UnOp(.log2),
    log10: UnOp(.log10),
    floor: UnOp(.floor),
    ceil: UnOp(.ceil),
    round: UnOp(.round),
    trunc_float: UnOp(.trunc_float),
    neg: UnOp(.neg),
    abs: UnOp(.abs),

    // Bit operations
    popcount: UnOp(.popcount),
    byte_swap: UnOp(.byte_swap),
    bit_reverse: UnOp(.bit_reverse),
    clz: UnOp(.clz),

    // Try variants
    try_cold: UnwrapErrunionPayload, // Same as try
    try_ptr: UnwrapErrunionPayloadPtr, // try on pointer
    try_ptr_cold: UnwrapErrunionPayloadPtr,

    // Overflow operations
    shl_with_overflow: OverflowOp(.shl_with_overflow),

    // Void/noreturn operations
    ret: Void, // Plain return
    trap: Void, // Unreachable trap
    breakpoint: Void, // Debug breakpoint
    atomic_store_unordered: AtomicWrite,
    atomic_store_monotonic: AtomicWrite,
    atomic_store_release: AtomicWrite,
    atomic_store_seq_cst: AtomicWrite,
    memset: Memset, // Memory set - marks dest as defined
    memset_safe: Memset, // Same as memset with safety checks
    memmove: Memmove, // Memory move - propagates undefined from src to dest
    prefetch: Void,
    set_err_return_trace: Void,
    save_err_return_trace_index: Void,
    vector_store_elem: Void,
    c_va_end: Void,

    // Error trace / addresses
    err_return_trace: Void,
    c_va_start: Void,
    frame_addr: Void,

    // Runtime nav pointer
    runtime_nav_ptr: Void,

    // Inferred allocs
    inferred_alloc: Void,
    inferred_alloc_comptime: Void,

    // Atomic operations
    atomic_load: Void,
    atomic_rmw: AtomicWrite,
    cmpxchg_weak: AtomicWrite,
    cmpxchg_strong: AtomicWrite,

    // Shuffle operations
    shuffle_one: Void,
    shuffle_two: Void,

    // C varargs
    c_va_arg: TransferOp,
    c_va_copy: TransferOp,

    // WASM operations
    wasm_memory_grow: Void,
    wasm_memory_size: Void,
    work_group_id: Void,
    work_group_size: Void,
    work_item_id: Void,

    // Mul add
    mul_add: Void,

    // Assembly
    assembly: Void,

    // Tag/error name
    tag_name: Void,
    error_name: Void,
};

/// Binary operation tag - produces scalar result from two operands
pub fn BinOp(comptime tag: anytype) type {
    return struct {
        lhs: Src,
        rhs: Src,
        /// Whether an addition or subtraction can't wrap or saturate
        is_exact: bool = false,

        pub fn apply(self: @This(), state: State, index: usize) !void {
            // Binary operations produce scalar results
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
            // Binary operations produce defined results (the operation executed)
            try splat(tag, state, index, self);
        }
    };
}

/// Transfer operation - creates scalar result, lets analyses handle transfer
/// Used for operations like fpext, etc.
pub const TransferOp = struct {
    src: Src,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Create a scalar result - analyses will handle any property transfer
        _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{} });
        // The result is defined (the transfer operation executed)
        // Let each analysis decide how to handle this operation
        try splat(.transfer_op, state, index, self);
    }
};

/// Slice field pointer operations - gets pointer to a slice component (ptr or len).
/// Used for ptr_slice_ptr_ptr and ptr_slice_len_ptr.
/// These create pointer refinements, not scalars.
///
/// For ptr_slice_ptr_ptr: The result pointer's .to must point to the ORIGINAL slice
/// entity so that stores through it update the original struct field. Otherwise,
/// allocations stored via `container.items.ptr = new_alloc.ptr` won't be seen
/// as reachable from `container` at branch merge, causing false positive leaks.
pub const SliceFieldPtr = struct {
    src: Src,
    ty: core.Type,

    pub fn apply(self: @This(), state: State, index: usize) !void {
        // Get the source pointer refinement (pointer to the slice)
        const src_gid: ?Gid = switch (self.src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };

        const effective_src_gid = src_gid orelse {
            // Fall back to type-based creation for globals/constants
            const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
            splatInit(state.refinements, new_gid, state.ctx, .runtime);
            try splat(.slice_field_ptr, state, index, self);
            return;
        };

        const src_ref = state.refinements.at(effective_src_gid);
        const wants_slice = self.ty == .pointer and self.ty.pointer.to.* == .pointer;
        if (src_ref.* == .pointer_union and wants_slice) {
            // Like below, for each slice it can be
            const members = try state.refinements.list.allocator.dupe(Refinement.PointerInfo, src_ref.pointer_union.members);
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer_union = .{ .members = members } });
            try splat(.slice_field_ptr, state, index, self);
            return;
        }
        if (src_ref.* != .pointer) {
            // Not a pointer - fall back to type-based creation
            const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
            splatInit(state.refinements, new_gid, state.ctx, .runtime);
            try splat(.slice_field_ptr, state, index, self);
            return;
        }

        // Get the slice GID - this is what the source pointer points to
        const slice_gid = src_ref.pointer.info.to;
        const slice_ref = state.refinements.at(slice_gid);

        // For ptr_slice_ptr_ptr: slice is a pointer (pointer → region) AND result is pointer to pointer
        // Create a pointer whose .to is the slice GID, so stores update the original slice
        // But for ptr_slice_len_ptr, result is pointer to SCALAR, so we need type-based creation
        const result_is_ptr_to_ptr = self.ty == .pointer and self.ty.pointer.to.* == .pointer;
        const slice_is_ptr = slice_ref.* == .pointer or slice_ref.* == .pointer_union;
        if (slice_is_ptr and result_is_ptr_to_ptr) {
            // Create pointer pointing to the existing slice entity
            // DON'T call splatInit here - that would traverse into the existing slice
            // and overwrite its memory_safety (e.g., changing .interned to .stack).
            // The memory_safety.slice_field_ptr handler will set proper state on the new pointer.
            _ = try Inst.clobberInst(state.refinements, state.results, index, .{ .pointer = .{ .info = .{ .to = slice_gid } } });
            try splat(.slice_field_ptr, state, index, self);
            return;
        }

        // For ptr_slice_len_ptr or unexpected types, use type-based creation
        const new_gid = try Inst.clobberInst(state.refinements, state.results, index, try typeToRefinement(self.ty, state.refinements));
        splatInit(state.refinements, new_gid, state.ctx, .runtime);
        try splat(.slice_field_ptr, state, index, self);
    }
};

pub fn splat(comptime tag: anytype, state: State, index: usize, payload: anytype) !void {
    const tagName = @tagName(tag);
    inline for (Analyte.analyses, 0..) |Analysis, i| {
        if (@hasDecl(Analysis, tagName)) {
            const should = if (state.restrict) |restricted| @intFromEnum(restricted) == i else true;
            if (should) {
                try @field(Analysis, tagName)(state, index, payload);
            }
        }
    }
}

/// Called after each instruction, when everything that it changes is up to date.
pub fn splatAfterApply(state: State, index: usize, any_tag: AnyTag) !void {
    inline for (Analyte.analyses, 0..) |Analysis, i| {
        if (@hasDecl(Analysis, "after_apply")) {
            const should = if (state.restrict) |restricted| @intFromEnum(restricted) == i else true;
            if (should) try Analysis.after_apply(state, index, any_tag);
        }
    }
}

/// Called after paths were merged. Entities from `base_len` on were copied from one of them.
fn splatMergedPaths(comptime merge_tag: anytype, results: []const Inst, refinements: *Refinements, branches: []const ?State, base_len: Gid) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "merged_paths")) Analysis.merged_paths(merge_tag, results, refinements, branches, base_len);
    }
}

/// Called before another run of a loop that uses every element of a slice once. `before` is the state before the loop.
pub fn splatNextElement(before: *Refinements, refinements: *Refinements, slice_gid: Gid) !void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "next_element")) try Analysis.next_element(before, refinements, slice_gid);
    }
}

/// The value of an integer or boolean, if an analysis knows it.
pub fn splatKnownValue(refinements: *Refinements, gid: Gid) ?i64 {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "known_value")) return Analysis.known_value(refinements, gid);
    }
    return null;
}

/// Called when something that isn't analyzed can have changed any memory.
pub fn splatForgetValues(refinements: *Refinements) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "forget_values")) Analysis.forget_values(refinements);
    }
}

/// Whether something global was set between these two states of the program.
pub fn splatDefinesGlobals(before: *Refinements, after: *Refinements) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "defines_globals") and Analysis.defines_globals(before, after)) return true;
    }
    return false;
}

/// Called for each argument of a call whose function isn't analyzed.
pub fn splatCallNotFollowed(refinements: *Refinements, arg_gid: Gid) !void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "call_not_followed")) try Analysis.call_not_followed(refinements, arg_gid);
    }
}

/// Called at the end of each function to allow analyses to perform final checks.
/// Each analysis can implement `onFinish` to do end-of-function processing
/// (e.g., memory leak detection after all paths have been processed).
/// locals_are_stale: no path reached the end of the function, so its local results
/// don't describe a real state (see Inst.onFinish).
pub fn splatFinish(results: []Inst, ctx: *Context, refinements: *Refinements, return_gid: Gid, locals_are_stale: bool) !void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "onFinish")) {
            try Analysis.onFinish(results, ctx, refinements, return_gid, locals_are_stale);
        }
    }
}

/// Initialize analysis state for interned/comptime values that are NOT tracked globals.
/// These are compile-time constants (e.g., &global_value) and should have .interned memory_safety.
/// Different from splatInitGlobal which sets up tracked global variables.
pub fn splatInitInterned(refinements: *Refinements, gid: Gid) void {
    // Interned values are always defined - use the unified init (no ctx needed)
    splatInit(refinements, gid, null, .defined);
}

/// Initialize a new entity that was created from `ty`, the type of a constant that isn't a tracked global.
/// Unlike `splatInitInterned`, this knows which parts have a value, so it also covers what they point to.
pub fn splatInitInternedValue(refinements: *Refinements, gid: Gid, ty: Type) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_interned_targets")) {
            Analysis.init_interned_targets(refinements, gid, ty);
        }
    }
    splatInitInterned(refinements, gid);
}

/// Called for a constant address of a part of a global. `field` is null if the part isn't a field.
pub fn splatInitGlobalPart(refinements: *Refinements, gid: Gid, field: ?GlobalFieldInfo) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_global_part")) Analysis.init_global_part(refinements, gid, field);
    }
}

/// Called when the pointer at `gid` in a global is linked to the addresses at `target_gids`, one of
/// which it starts as. If `has_other`, it can also start as one that isn't tracked.
pub fn splatInitGlobalTarget(refinements: *Refinements, gid: Gid, target_gids: []const Gid, has_other: bool) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_global_target")) Analysis.init_global_target(refinements, gid, target_gids, has_other);
    }
}

/// Called for an optional inside of a global. `is_null` is null if it stands for several array elements,
/// and only some of them start as null.
pub fn splatInitGlobalOptional(refinements: *Refinements, gid: Gid, is_null: ?bool, loc: GlobalLocation) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_global_optional")) Analysis.init_global_optional(refinements, gid, is_null, loc);
    }
}

/// Mark what the initial value of a global points to as constant memory. `ty` is the type that the
/// global was created from.
pub fn splatInitGlobalTargets(refinements: *Refinements, gid: Gid, ty: Type) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_interned_targets")) Analysis.init_interned_targets(refinements, gid, ty);
    }
}

/// Called after `splatInitInternedValue` for a constant that a function returns.
fn splatInitInternedReturn(refinements: *Refinements, gid: Gid, ty: Type, ctx: *Context) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_interned_return")) Analysis.init_interned_return(refinements, gid, ty, ctx);
    }
}

/// Called by Inst.cond_br for a branch that can't run (error.BranchCannotRun), when the other
/// branch doesn't continue either. Without an error, the branch runs from `state`.
pub fn splatBranchCannotRun(state: State, params: CondBr, other_branch_fails: bool) !void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "branch_cannot_run")) try Analysis.branch_cannot_run(state, params, other_branch_fails);
    }
}

fn splatInitErrorReturn(refinements: *Refinements, gid: Gid) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_error_return")) {
            Analysis.init_error_return(refinements, gid);
        }
    }
}

/// Called after receiving a return value from a function call.
/// Allows analyses to process the returned value after callee state has been
/// merged into the caller.
pub fn splatCallReturn(refinements: *Refinements, return_gid: Gid) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "call_return")) {
            Analysis.call_return(refinements, return_gid);
        }
    }
}

/// Called by Inst.remap_br to set up each branch before execution.
/// Dispatches to analysis modules to handle remap-specific semantics:
/// - Success branch: old slice freed, new slice allocated, optional non-null
/// - Failure branch: old slice valid, optional null
pub fn splatRemapSetup(
    refinements: *Refinements,
    ctx: *Context,
    is_success: bool,
    old_slice_gid: Gid,
    result_gid: Gid,
) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "remap_setup")) {
            Analysis.remap_setup(refinements, ctx, is_success, old_slice_gid, result_gid);
        }
    }
}

/// Source location info for global variable definitions
pub const GlobalLocation = struct {
    file: []const u8,
    line: u32,
    column: u32,
};

/// Field pointer info for global struct field pointers.
/// Used by fieldparentptr_safety to track field pointer origins.
pub const GlobalFieldInfo = struct {
    field_index: usize,
    container_type_id: Refinements.Tid,
};

/// Special exception to the "typeToRefinement is structural only" rule.
/// `.undefined` in the codegen type stream carries AIR semantic information that would
/// otherwise be lost, so analyses that care can initialize the freshly-created
/// refinement here.
pub fn splatInitUndefined(refinements: *Refinements, ref: *Refinement, meta: Meta) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_undefined")) {
            Analysis.init_undefined(refinements, ref, meta);
        }
    }
}

/// Initialize a global variable refinement.
/// Dispatches to init_global handlers to set up analysis state (e.g., undefined tracking, null state).
/// ptr_gid is the pointer to the global, pointee_gid is what it points to.
/// field_info is set for struct field pointers to track @fieldParentPtr origins.
pub fn splatInitGlobal(
    refinements: *Refinements,
    ptr_gid: Gid,
    pointee_gid: Gid,
    ctx: *Context,
    is_undefined: bool,
    is_null: bool,
    loc: GlobalLocation,
    field_info: ?GlobalFieldInfo,
) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_global")) {
            Analysis.init_global(refinements, ptr_gid, pointee_gid, ctx, is_undefined, is_null, loc, field_info);
        }
    }
}

/// Initialize analysis state for a refinement.
/// Dispatches to init handlers in each analysis module.
/// - defined: interned/global value, known to be defined
/// - undefined: interned/global value, known to be undefined
/// - runtime: stack/heap value, analysis modules leave state null for tag handlers to set
/// ctx is optional - only needed for runtime state where tag handlers may use it
pub fn splatInit(refinements: *Refinements, gid: Gid, ctx: ?*Context, state: InitState) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init")) {
            Analysis.init(refinements, gid, ctx, state);
        }
    }
}

/// Initialize the entrypoint's return slot.
/// The entrypoint (main function) has no tag handler, so we need to explicitly
/// initialize state for the return slot. Uses .runtime for general init, then
/// dispatches to init_entrypoint_return_slot for analysis-specific setup.
pub fn splatInitEntrypointReturnSlot(refinements: *Refinements, gid: Gid, ctx: ?*Context) void {
    // First do runtime init for analyses that need it (e.g., undefined_safety)
    splatInit(refinements, gid, ctx, .runtime);
    // Then dispatch to entrypoint-specific handlers (e.g., memory_safety sets .stack)
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_entrypoint_return_slot")) {
            Analysis.init_entrypoint_return_slot(refinements, gid, ctx orelse
                @panic("entrypoint return-slot initialization requires Context"));
        }
    }
}

/// Create the value of a parameter of the entrypoint. The runtime's startup code makes it before
/// the program starts and it outlives the program, so it is initialized like a constant.
pub fn initEntrypointArg(refinements: *Refinements, ty: Type) Gid {
    const ref = typeToRefinement(ty, refinements) catch @panic("out of memory creating an entrypoint argument");
    const gid = refinements.appendEntity(ref) catch @panic("out of memory creating an entrypoint argument");
    splatInitInternedValue(refinements, gid, ty);
    return gid;
}

/// Called for a new value that C code made. It is initialized like a constant before.
pub fn splatInitCallerValue(refinements: *Refinements, gid: Gid, ctx: *Context) void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_caller_value")) Analysis.init_caller_value(refinements, gid, ctx);
    }
}

/// Called for memory that an exported function lets C code write, with everything that it refers to.
pub fn splatWrittenByC(refinements: *Refinements, gid: Gid, ctx: *Context) void {
    var reached: std.AutoArrayHashMapUnmanaged(Gid, void) = .empty;
    defer reached.deinit(ctx.allocator);
    reached.put(ctx.allocator, gid, {}) catch @panic("out of memory");
    var next: usize = 0;
    while (next < reached.count()) : (next += 1) {
        const current = reached.keys()[next];
        inline for (Analyte.analyses) |Analysis| {
            if (@hasDecl(Analysis, "written_by_c")) Analysis.written_by_c(refinements, current, ctx);
        }
        // Values can refer to each other, so each one is added once
        switch (refinements.at(current).*) {
            .pointer => |p| reached.put(ctx.allocator, p.info.to, {}) catch @panic("out of memory"),
            .pointer_union => |p| for (p.members) |member| reached.put(ctx.allocator, member.to, {}) catch @panic("out of memory"),
            inline .optional, .errorunion => |data| reached.put(ctx.allocator, data.to, {}) catch @panic("out of memory"),
            .@"struct" => |s| for (s.fields) |field| reached.put(ctx.allocator, field, {}) catch @panic("out of memory"),
            .@"union" => |u| for (u.fields) |field| reached.put(ctx.allocator, field orelse continue, {}) catch @panic("out of memory"), // inactive variant
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }
}

/// Whether this is a constant, a global, or what a null C pointer points to.
pub fn splatIsStatic(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "is_static") and Analysis.is_static(refinements, gid)) return true;
    }
    return false;
}

/// Whether C code made this memory, so that CLR only assumes what is in it.
pub fn splatIsFromCaller(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "is_from_caller") and Analysis.is_from_caller(refinements, gid)) return true;
    }
    return false;
}

/// Initialize a call's return slot.
/// When Inst.call creates a return slot for a function call, the callee may return
/// a different GID (not using the provided return_slot). The original return_slot
/// entities become orphaned but remain in the table. They need valid memory_safety
/// so testValid doesn't fail on them.
pub fn splatInitCallReturnSlot(refinements: *Refinements, gid: Gid, ctx: ?*Context) void {
    // First do runtime init for analyses that need it (e.g., undefined_safety)
    splatInit(refinements, gid, ctx, .runtime);
    // Then dispatch to call-return-slot-specific handlers (e.g., memory_safety sets .stack)
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "init_call_return_slot")) {
            Analysis.init_call_return_slot(refinements, gid, ctx orelse
                @panic("call return-slot initialization requires Context"));
        }
    }
}

/// Merge early returns into the current refinements.
/// Each early_return is a state snapshot at a return point.
/// Called at function end to produce the final merged state for all entities.
/// This is essential for in-out parameters: if one return path sets a value
/// and another doesn't, the merged result should be "conflicting".
/// Only merges entities with GID < base_gid (caller-owned entities).
pub fn splatMergeEarlyReturns(
    results: []Inst,
    ctx: *Context,
    refinements: *Refinements,
    early_returns: []const State,
    base_gid: Gid,
) !void {
    const allocator = ctx.allocator;

    // With only one path to the end of the function, there is nothing to merge: what it left behind is
    // the result. Merging would copy the global and the returned pointer to an allocation apart.
    if (early_returns.len == 1 and !hasFinalReturn(results)) {
        std.mem.swap(Refinements, refinements, early_returns[0].refinements);
        refinements.returned = null; // what this function returned, not its caller
        // The rest of the function doesn't return, so what its locals refer to is gone. Arguments are
        // older than the path.
        for (results) |*inst| {
            if (inst.inst_tag == null or inst.inst_tag.? != .arg) inst.refinement = null;
        }
        // The path can have returned from a loop. Only the loops that the caller is in still run.
        std.mem.swap(@TypeOf(refinements.counted_runs), &refinements.counted_runs, &early_returns[0].refinements.counted_runs);
        return;
    }

    // NOTE: Leak detection for early returns now happens at ret_safe time,
    // via checkEarlyReturnLeaks in memory_safety.zig. This catches leaks
    // at the point they occur (when the return executes) rather than here
    // at merge time. See test 183 for an example.

    // Build clean States with current results and no dangling pointers
    // The early_returns may have stale results/branch_returns pointers
    const branches = try allocator.alloc(State, early_returns.len);
    defer allocator.free(branches);

    for (early_returns, 0..) |er, i| {
        branches[i] = State{
            .ctx = ctx,
            .results = results, // Use current results, not stale pointer
            .refinements = er.refinements, // Use the cloned refinements
            .return_gid = er.return_gid,
            .shared_len = er.shared_len,
            // Don't copy branch_returns - it may point to freed stack memory
            // branchIsUnreachable will skip the check when null
        };
    }

    // Only entities older than this call are the same in every returning path. Paths
    // leave at different points, so later GIDs can name unrelated entities.
    try splatMerge(.early_return, results, ctx, refinements, branches, base_gid, base_gid, null);

    // Also merge the return value from all early_returns.
    // The return_gid is not in the results table (ret_safe sets result to void),
    // so splatMerge won't find it. We need to handle it separately.
    if (early_returns.len > 0) {
        const return_gid = early_returns[0].return_gid;

        // Build branch_gids array - all branches use the same return_gid
        const branch_gids = try allocator.alloc(?Gid, branches.len);
        defer allocator.free(branch_gids);
        for (branches, 0..) |_, i| {
            branch_gids[i] = return_gid;
        }

        // Build filtered branches (null for unreachable)
        const filtered = try allocator.alloc(?State, branches.len);
        defer allocator.free(filtered);
        for (branches, 0..) |branch, i| {
            filtered[i] = if (branchIsUnreachable(branch)) null else branch;
        }

        // Use a separate merged set for return value
        var merged: Merged = .init(allocator);
        defer merged.deinit();

        // Early returns don't need copy tracking (no orphan detection)
        var copied_dummy = std.AutoHashMap(Gid, void).init(allocator);
        defer copied_dummy.deinit();

        try mergeRefinementRecursive(
            .early_return,
            allocator,
            ctx,
            refinements,
            return_gid,
            filtered,
            branch_gids,
            &merged,
            &copied_dummy,
            base_gid,
        );
    }
}

/// Recursively copy analytes from src to dst refinements, following both structures in parallel.
/// dst_gid and src_gid are corresponding entities in the two tables (same position in type structure).
fn copyAnalytesRecursive(dst_refinements: *Refinements, src_refinements: *Refinements, dst_gid: Gid, src_gid: Gid) void {
    var followed: Refinements.Followed = .{ .allocator = dst_refinements.list.allocator };
    defer followed.deinit();
    copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_gid, src_gid, &followed);
}

fn copyAnalytesRecursiveOnce(dst_refinements: *Refinements, src_refinements: *Refinements, dst_gid: Gid, src_gid: Gid, followed: *Refinements.Followed) void {
    const src_ref = src_refinements.at(src_gid);
    const dst_ref = dst_refinements.at(dst_gid);

    switch (src_ref.*) {
        .scalar => |s| {
            dst_ref.scalar.analyte = s.analyte;
        },
        .pointer => |p| {
            dst_ref.pointer.analyte = p.analyte;
            // Recurse to pointee
            if (followed.isFirstPair(dst_ref.pointer.info.to, p.info.to)) copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_ref.pointer.info.to, p.info.to, followed);
        },
        .optional => |o| {
            dst_ref.optional.analyte = o.analyte;
            // Recurse to inner value
            copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_ref.optional.to, o.to, followed);
        },
        .errorunion => |e| {
            dst_ref.errorunion.analyte = e.analyte;
            // Recurse to payload
            copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_ref.errorunion.to, e.to, followed);
        },
        .@"struct" => |s| {
            dst_ref.@"struct".analyte = s.analyte;
            // Recurse to each field
            for (dst_ref.@"struct".fields, s.fields) |dst_field, src_field| {
                copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_field, src_field, followed);
            }
        },
        .@"union" => |u| {
            dst_ref.@"union".analyte = u.analyte;
            // Recurse to each field (if initialized)
            for (dst_ref.@"union".fields, u.fields) |dst_field_opt, src_field_opt| {
                const dst_field = dst_field_opt orelse continue;
                const src_field = src_field_opt orelse continue;
                copyAnalytesRecursiveOnce(dst_refinements, src_refinements, dst_field, src_field, followed);
            }
        },
        .void, .unimplemented, .noreturn => {},
    }
}

/// Called for each orphaned entity detected during branch merge or function end.
/// An orphaned entity is one that was created but is no longer reachable.
/// Analysis modules can implement `orphaned` to handle these (e.g., detect leaked allocations).
///
/// Parameters:
/// - ctx: Analysis context
/// - refinements: Main refinements table
/// - orphan_refinements: The refinements table containing the orphaned entity
///   (may be same as refinements for function_end, or branch's table for branch_merge)
/// - gid: The orphaned entity's GID
/// - copied_from_branch: Set of GIDs that were copied to parent (for branch_merge context)
/// - orphan_ctx: Rich context describing how/where the orphaning occurred
pub fn splatOrphaned(
    ctx: *Context,
    refinements: *Refinements,
    orphan_refinements: *Refinements,
    gid: Gid,
    copied_from_branch: ?*const std.AutoHashMap(Gid, void),
    orphan_ctx: core.OrphanContext,
) !void {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "orphaned")) {
            try Analysis.orphaned(ctx, refinements, orphan_refinements, gid, copied_from_branch, orphan_ctx);
        }
    }
}

/// Convert a merge tag to a BranchType for orphan context.
/// Returns null for merge types that shouldn't trigger orphan detection (like early_return).
fn mergeToBranchType(comptime merge_tag: anytype) ?core.BranchType {
    const tag_name = @tagName(merge_tag);
    if (comptime std.mem.eql(u8, tag_name, "cond_br")) return .cond_br;
    if (comptime std.mem.eql(u8, tag_name, "switch_br")) return .switch_br;
    if (comptime std.mem.eql(u8, tag_name, "loop")) return .loop;
    if (comptime std.mem.eql(u8, tag_name, "loop_switch_br")) return .loop_switch_br;
    // early_return and other merge types don't trigger orphan detection
    return null;
}

/// Check if a branch is "unreachable" for post-branch code merge purposes.
/// A branch is unreachable if:
/// - It returned (branch_returns is true)
/// - It contains a .noreturn result (panic, unreachable, etc.)
///
/// Note: When branch_returns is null (e.g., for early_returns merging),
/// we skip the noreturn check since the results may not correspond to
/// the branch's refinements table.
pub fn branchIsUnreachable(branch: State) bool {
    // Check if branch returned
    if (branch.branch_returns) |br| {
        if (br.*) return true;
    } else {
        // No branch_returns tracking - this is likely an early_returns context
        // where results and refinements may not match. Skip noreturn check.
        return false;
    }

    // Check for noreturn refinement (panic, unreachable, etc.)
    for (branch.results) |result| {
        const eidx = result.refinement orelse continue;
        if (branch.refinements.at(eidx).* == .noreturn) {
            return true;
        }
    }
    return false;
}

/// Merge branch results after a conditional or switch.
/// Walks through all result slots and calls each analysis's merge function.
/// Analysis modules can implement `merge` to handle their specific fields.
///
/// Multiple result slots may reference the same GID internally. We track
/// which GID values have been merged to avoid re-merging the same entity.
/// If merge_base_gid is non-null, only merge entities with GID < merge_base_gid.
/// This is used by early_returns merging to skip callee-owned entities.
pub fn splatMerge(
    comptime merge_tag: anytype,
    results: []Inst,
    ctx: *Context,
    refinements: *Refinements,
    branches: []const State,
    merge_base_gid: ?Gid,
    branch_base_len: ?Gid,
    /// Optional hashmap to track GIDs created by copyTo across nested merges.
    /// Pass the same hashmap through nested cond_br/switch_br calls to accumulate
    /// all copyTo destinations. Used by orphan detection to skip stale copies.
    parent_copied_gids: ?*std.AutoHashMap(Gid, void),
) !void {
    const allocator = ctx.allocator;

    // Use provided base_len if available, otherwise calculate from current refinements.
    // branch_base_len should be passed when entities were added to parent after cloning branches.
    const base_len = branch_base_len orelse @as(Gid, @intCast(refinements.list.items.len));
    const outer_base_len = ctx.merge_base_len;
    ctx.merge_base_len = base_len;
    defer ctx.merge_base_len = outer_base_len;

    // Build filtered branch array - null for unreachable
    const filtered = try allocator.alloc(?State, branches.len);
    defer allocator.free(filtered);

    for (branches, 0..) |branch, i| {
        filtered[i] = if (branchIsUnreachable(branch))
            null
        else
            branch;
    }

    // Track merged GIDs to avoid re-merging the same entity
    var merged: Merged = .init(allocator);
    defer merged.deinit();

    // Track branch GIDs that were "consumed" by copying to parent
    // These should not be treated as orphaned
    var copied_from_branch = std.AutoHashMap(Gid, void).init(allocator);
    defer copied_from_branch.deinit();

    // Reusable array for branch GID values
    const branch_gids = try allocator.alloc(?Gid, filtered.len);
    defer allocator.free(branch_gids);

    // Walk through all result slots
    for (results, 0..) |*result, result_idx| {
        const orig_gid = result.refinement orelse continue;

        // For early_returns merging, skip callee-owned entities (GID >= base_gid).
        // Different return paths naturally have different values for return values
        // and local variables - that's not an error.
        if (merge_base_gid) |base_gid| {
            if (orig_gid >= base_gid) continue;
        }

        // Build branch GID array for this result slot
        // Check bounds: early_returns may have fewer entities than current refinements
        for (filtered, 0..) |branch_opt, i| {
            if (branch_opt) |branch| {
                if (branch.results[result_idx].refinement) |gid| {
                    // Only include if GID exists in this branch's refinements
                    if (gid < branch.refinements.list.items.len) {
                        branch_gids[i] = gid;
                    } else {
                        branch_gids[i] = null; // Entity created after this return
                    }
                } else {
                    branch_gids[i] = null;
                }
            } else {
                branch_gids[i] = null;
            }
        }

        // Check if branches changed the entity GID for this result slot.
        // If only reachable branches have a consistent entity GID different from orig,
        // update the parent's result to use that entity (e.g., br overwrites block result).
        var consistent_branch_gid: ?Gid = null;
        var all_same = true;
        for (branch_gids) |gid_opt| {
            const gid = gid_opt orelse continue; // Skip unreachable branches
            if (consistent_branch_gid) |prev| {
                if (prev != gid) {
                    all_same = false;
                    break;
                }
            } else {
                consistent_branch_gid = gid;
            }
        }
        if (all_same) {
            if (consistent_branch_gid) |new_gid| {
                if (new_gid != orig_gid) {
                    // All reachable branches have same entity, different from orig.
                    // Check if it's a new entity created by branches (GID >= base_len)
                    if (new_gid >= base_len) {
                        // Entity only exists in branch refinements - copy to parent
                        for (filtered) |branch_opt| {
                            const branch = branch_opt orelse continue;
                            const src_ref = branch.refinements.at(new_gid).*;

                            // Track source GIDs that will be consumed by this copy
                            // The source entity itself and all reachable nested entities
                            try copied_from_branch.put(new_gid, {});
                            try Refinement.collectReachableGids(src_ref, branch.refinements, &copied_from_branch);

                            // Track destination GIDs for nested merge propagation
                            const pre_copy_len = refinements.list.items.len;

                            const copied_gid = if (Refinement.pointerTargetsExistInDestination(new_gid, branch.refinements, base_len))
                                try Refinement.copyValuePreservingPointerTargets(new_gid, branch.refinements, refinements, base_len)
                            else
                                try Refinement.copyTo(
                                    src_ref,
                                    branch.refinements,
                                    refinements,
                                );

                            // Record all destination GIDs created by copyTo
                            // These are "merge products" that shouldn't be flagged as orphans in outer merges
                            if (parent_copied_gids) |pcg| {
                                for (pre_copy_len..refinements.list.items.len) |dest_gid| {
                                    try pcg.put(@intCast(dest_gid), {});
                                }
                            }

                            result.refinement = copied_gid;
                            // Don't update branch_gids - they need to stay pointing to
                            // original branch entities for mergeRefinementRecursive to look them up
                            break;
                        }
                    } else {
                        // Entity already exists in parent - just update result
                        result.refinement = new_gid;
                    }
                }
            }
        }

        // Recursively merge this refinement and all nested refinements
        // Use the (possibly updated) result.refinement as the merge target
        try mergeRefinementRecursive(
            merge_tag,
            allocator,
            ctx,
            refinements,
            result.refinement.?,
            filtered,
            branch_gids,
            &merged,
            &copied_from_branch,
            base_len,
        );
    }

    // Branches also store to globals, which no result slot has to refer to. Globals are created
    // before any code runs, so they have the same GID in every branch.
    //
    // A function's own table already has what it leaves in globals if it gets to its end. Only a
    // function that has no return there depends on the returning paths. A caller only relies on
    // what those did if they succeeded, so paths that return an error don't count then, unless
    // there are no others.
    const merges_globals = merge_tag != .early_return or !hasFinalReturn(results);
    const any_success = for (filtered) |branch_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        if (!returnsError(branch)) break true;
    } else false;

    var globals = refinements.global_map.valueIterator();
    while (globals.next()) |global_gid| {
        if (!merges_globals) break;
        for (filtered, branch_gids) |branch_opt, *gid| {
            gid.* = null;
            const branch = branch_opt orelse continue; // unreachable branch
            if (merge_tag == .early_return and any_success and returnsError(branch)) continue;
            gid.* = global_gid.*;
        }
        try mergeRefinementRecursive(
            merge_tag,
            allocator,
            ctx,
            refinements,
            global_gid.*,
            filtered,
            branch_gids,
            &merged,
            &copied_from_branch,
            base_len,
        );
    }

    splatMergedPaths(merge_tag, results, refinements, filtered, base_len);

    // Detect orphaned entities: created by branch but not reachable after merge
    // Skip orphan detection for early_return merges - those are handled by onFinish
    const branch_type = mergeToBranchType(merge_tag);
    if (branch_type) |bt| {
        const orphan_ctx: core.OrphanContext = .{
            .branch_merge = .{
                .meta = ctx.meta,
                .branch_type = bt,
                .base_len = base_len,
            },
        };

        for (filtered) |branch_opt| {
            const branch = branch_opt orelse continue;
            const branch_len = branch.refinements.list.items.len;

            // Check entities created by this branch (indices >= base_len)
            // Skip if branch has no new entities (branch_len <= base_len)
            if (branch_len <= base_len) continue;

            for (base_len..branch_len) |gid_usize| {
                const gid: Gid = @intCast(gid_usize);
                // Skip if this entity was copied to parent (not truly orphaned)
                if (copied_from_branch.contains(gid)) continue;
                // Skip if this entity was created by copyTo in a nested merge (stale copy)
                // These are "merge products" that exist in the branch but represent already-handled allocations
                if (parent_copied_gids) |pcg| {
                    if (pcg.contains(gid)) continue;
                }
                // If not in merged set, it's orphaned (unreachable from results)
                if (!merged.entities.contains(gid)) {
                    try splatOrphaned(ctx, refinements, branch.refinements, gid, &copied_from_branch, orphan_ctx);
                }
            }
        }
    }
}

fn splatPreserveEarlyReturnPayload(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "preserve_early_return_payload")) {
            if (Analysis.preserve_early_return_payload(refinements, gid)) return true;
        }
    }
    return false;
}

/// Ask the analyses whether the wrapper at gid is known to hold no payload.
pub fn splatPayloadAbsent(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "payload_absent")) {
            if (Analysis.payload_absent(refinements, gid)) return true;
        }
    }
    return false;
}

/// Whether an analysis knows that the optional has a value.
pub fn splatPayloadPresent(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "payload_present")) {
            if (Analysis.payload_present(refinements, gid)) return true;
        }
    }
    return false;
}

/// Whether a function returns outside of blocks, so that its own table describes a path that exists
/// at runtime. Otherwise it returned only from nested blocks, e.g. out of a while (true).
pub fn hasFinalReturn(results: []const Inst) bool {
    for (results) |inst| {
        const inst_tag = inst.inst_tag orelse continue; // skipped instruction
        switch (inst_tag) {
            .ret_safe, .ret_load, .ret_ptr => return true,
            else => {},
        }
    }
    return false;
}

/// Whether a returning path is known to return an error.
pub fn returnsError(branch: State) bool {
    const return_ref = branch.refinements.at(branch.return_gid).*;
    if (return_ref != .errorunion) return false;
    const payload_gid = return_ref.errorunion.to;
    switch (branch.refinements.at(payload_gid).*) {
        .unimplemented => return true,
        .void => return false,
        else => {},
    }
    return splatTargetAbsent(branch.refinements, payload_gid);
}

/// Whether the entity at gid is only a stand-in for a value that a known null or error doesn't have.
pub fn splatTargetAbsent(refinements: *Refinements, gid: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "target_absent")) {
            if (Analysis.target_absent(refinements, gid)) return true;
        }
    }
    return false;
}

/// Drop branches whose wrapper holds no payload, so their stale payload slot isn't
/// merged as a candidate value. Does nothing if no branch holds a payload.
fn dropAbsentPayloads(branches: []const ?State, branch_gids: []?Gid) void {
    const any_present = for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        if (!splatPayloadAbsent(branch.refinements, gid)) break true;
    } else false;
    if (!any_present) return;

    for (branches, branch_gids) |branch_opt, *gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt.* orelse continue; // not present in this branch
        if (splatPayloadAbsent(branch.refinements, gid)) gid_opt.* = null;
    }
}

/// Merge a specific GID across terminal states by result index.
/// Used for entities created inside switch cases that don't exist in main results.
pub fn splatMergeByGid(
    comptime merge_tag: anytype,
    refinements: *Refinements,
    orig_gid: Gid,
    ctx: *Context,
    branches: []const State,
    result_idx: usize,
    base_len: Gid,
) !void {
    const allocator = ctx.allocator;

    // Build filtered branch array
    const filtered = try allocator.alloc(?State, branches.len);
    defer allocator.free(filtered);

    for (branches, 0..) |branch, i| {
        filtered[i] = if (branchIsUnreachable(branch)) null else branch;
    }

    // Build branch_gids array from result index
    const branch_gids = try allocator.alloc(?Gid, branches.len);
    defer allocator.free(branch_gids);

    for (filtered, 0..) |branch_opt, i| {
        if (branch_opt) |branch| {
            branch_gids[i] = branch.results[result_idx].refinement;
        } else {
            branch_gids[i] = null;
        }
    }

    // Merge recursively
    var merged: Merged = .init(allocator);
    defer merged.deinit();

    // splatMergeByGid doesn't do orphan detection, so use dummy
    var copied_dummy = std.AutoHashMap(Gid, void).init(allocator);
    defer copied_dummy.deinit();

    try mergeRefinementRecursive(
        merge_tag,
        allocator,
        ctx,
        refinements,
        orig_gid,
        filtered,
        branch_gids,
        &merged,
        &copied_dummy,
        base_len,
    );
}

/// Follow .to field for each branch's gid, updating branch_gids in place.
/// When a branch has .unimplemented at that GID (e.g., error union error-state payload),
/// we skip it by setting gid to null - there's nothing valid to follow.
fn followBranchGids(
    comptime ref_tag: std.meta.Tag(Refinement),
    branches: []const ?State,
    branch_gids: []?Gid,
) void {
    for (branches, branch_gids) |branch_opt, *gid| {
        const branch = branch_opt orelse continue;
        const current_gid = gid.* orelse continue;
        const ref = branch.refinements.at(current_gid).*;
        // Skip .unimplemented - this happens for error union payloads in error state
        if (ref == .unimplemented) {
            gid.* = null;
            continue;
        }
        // Branches can diverge structurally after stores/aggregate construction.
        // If a branch no longer has the expected tag at this position, drop it
        // from this merge path instead of panicking on a mismatched union access.
        if (std.meta.activeTag(ref) != ref_tag) {
            gid.* = null;
            continue;
        }
        gid.* = if (ref_tag == .pointer)
            @field(ref, @tagName(ref_tag)).info.to
        else
            @field(ref, @tagName(ref_tag)).to;
    }
}

/// Recursively merge a refinement and its nested refinements.
/// Calls analysis merge functions at each node, then recurses into children.
/// Everything the pointer value at gid may point at. Borrows from the table.
/// Everything a pointer can point to, to change it. Empty if this isn't a pointer.
fn pointerInfos(refinements: *Refinements, gid: Gid) []Refinement.PointerInfo {
    return switch (refinements.at(gid).*) {
        .pointer => |*p| (&p.info)[0..1],
        .pointer_union => |p| p.members,
        else => &.{}, // e.g. an integer cast to a pointer
    };
}

/// Set the length of a slice, or of everything it can be. Null means unknown.
pub fn setLength(refinements: *Refinements, gid: Gid, len: ?usize) void {
    for (pointerInfos(refinements, gid)) |*info| info.len = len;
}

/// Called where the length of a slice variable can be changed.
pub fn forgetLength(refinements: *Refinements, gid: Gid) void {
    for (pointerInfos(refinements, gid)) |*info| {
        info.len = null;
        info.whole = false;
    }
}

/// Set the length of a slice of the first `len` elements of what it refers to.
pub fn setPartLength(refinements: *Refinements, gid: Gid, len: usize) void {
    for (pointerInfos(refinements, gid)) |*info| info.len = partLength(refinements, info.*, len);
}

/// The length to record for a pointer to the first `len` elements. Null if a sampled array has no
/// own entity for each of them, since the length would look like that of the whole array.
fn partLength(refinements: *Refinements, info: Refinement.PointerInfo, len: usize) ?usize {
    const array_gid = pointedToArray(refinements, info) orelse return len; // elements aren't told apart
    const array = refinements.at(array_gid).@"struct";
    return if (array.is_sample and len >= array.fields.len) null else len;
}

/// The array this points to, if it has more elements than the pointer covers.
fn longerArray(refinements: *Refinements, info: Refinement.PointerInfo) ?Gid {
    const len = info.len orelse return null; // not known to be shorter
    const array_gid = pointedToArray(refinements, info) orelse return null; // has no separate elements
    return if (len < refinements.at(array_gid).@"struct".fields.len) array_gid else null;
}

/// Let a pointer to the first elements of a longer array point to an array of only these, so a load
/// or store of the whole value leaves the others alone. The elements are the same entities. Returns
/// the original targets for `restoreTargets`, or null if there is no longer array.
fn narrowTargets(refinements: *Refinements, pointer_gid: Gid) !?[]Gid {
    for (pointerInfos(refinements, pointer_gid)) |info| {
        if (longerArray(refinements, info) != null) break;
    } else return null;

    const allocator = refinements.list.allocator;
    const targets = try allocator.alloc(Gid, pointerInfos(refinements, pointer_gid).len);
    for (targets, 0..) |*target, i| {
        const info = pointerInfos(refinements, pointer_gid)[i];
        target.* = info.to;
        const array_gid = longerArray(refinements, info) orelse continue; // all of it is meant
        const array = refinements.at(array_gid).@"struct";
        const part_gid = try refinements.appendEntity(.{ .@"struct" = .{
            .multiplicity = array.multiplicity,
            .analyte = try array.analyte.copy(allocator),
            .fields = try allocator.dupe(Gid, array.fields[0..info.len.?]),
            .type_id = array.type_id,
            .is_array = true,
        } });
        pointerInfos(refinements, pointer_gid)[i].to = part_gid; // the table can have moved
    }
    return targets;
}

fn restoreTargets(refinements: *Refinements, pointer_gid: Gid, targets: []Gid) void {
    const allocator = refinements.list.allocator;
    for (pointerInfos(refinements, pointer_gid), targets) |*info, target| {
        if (info.to == target) continue; // wasn't replaced
        const part_gid = info.to;
        info.to = target;
        const part = refinements.at(part_gid).@"struct";
        part.analyte.deinit(allocator);
        allocator.free(part.fields);
        refinements.at(part_gid).* = .void; // nothing refers to it anymore
    }
    allocator.free(targets);
}

fn pointerCandidates(refinements: *Refinements, gid: Gid) []const Refinement.PointerInfo {
    return switch (refinements.at(gid).*) {
        .pointer => |*p| (&p.info)[0..1],
        .pointer_union => |p| p.members,
        else => @panic("pointer merge branch did not contain a pointer"),
    };
}

/// Add a possible value of a pointer unless it's known. Slices of the same memory with different
/// lengths are one candidate, and its length is unknown.
fn addCandidate(
    allocator: std.mem.Allocator,
    members: *std.ArrayListUnmanaged(Refinement.PointerInfo),
    candidate: Refinement.PointerInfo,
) !void {
    for (members.items) |*existing| {
        var other = candidate;
        other.len = existing.len;
        other.dangling = existing.dangling;
        other.filled = existing.filled;
        other.whole = existing.whole;
        if (!std.meta.eql(existing.*, other)) continue;
        if (existing.len != candidate.len) existing.len = null;
        existing.dangling = existing.dangling or candidate.dangling;
        existing.filled = existing.filled and candidate.filled;
        existing.whole = existing.whole and candidate.whole;
        return;
    }
    try members.append(allocator, candidate);
}

fn samePointerTargets(lhs: []const Refinement.PointerInfo, rhs: []const Refinement.PointerInfo) bool {
    if (lhs.len != rhs.len) return false;
    for (lhs, rhs) |l, r| {
        if (l.to != r.to or l.len != r.len) return false;
    }
    return true;
}

/// Whether an early return's pointer target should survive the merge: it exists on
/// that path and no other path has freed it. A target older than the call is one
/// shared entity, so it can't be live on one path and freed on another.
fn isPreservedCandidate(refinements: *Refinements, branch: State, candidate: Refinement.PointerInfo, base_len: Gid) bool {
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "target_absent")) {
            if (Analysis.target_absent(branch.refinements, candidate.to)) return false;
        }
    }
    if (candidate.to >= base_len) return true;
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "ended_on_other_path")) {
            if (Analysis.ended_on_other_path(refinements, branch.refinements, candidate.to)) return false;
        }
    }
    return true;
}

/// Whether some path carries out a tracked allocation worth preserving.
fn anyPreservedCandidate(refinements: *Refinements, branches: []const ?State, branch_gids: []const ?Gid, base_len: Gid) bool {
    for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        for (pointerCandidates(branch.refinements, gid)) |candidate| {
            if (!splatPreserveEarlyReturnPayload(branch.refinements, candidate.to)) continue;
            if (isPreservedCandidate(refinements, branch, candidate, base_len)) return true;
        }
    }
    return false;
}

/// How many entities an early return shares with the function's table. It can point to what the function made before
/// the branch that returned, which is newer than the base_len of the merge.
fn sharedWithReturn(refinements: *Refinements, early_return: State) Gid {
    return @min(early_return.shared_len, @as(Gid, @intCast(refinements.list.items.len)));
}

/// Replace a pointer slot with every target it may hold after the branches: one
/// pointer if they agree on a single target, a pointer union otherwise. The slot
/// keeps its own analysis state; candidates only describe provenance.
fn mergePointerCandidates(
    allocator: std.mem.Allocator,
    refinements: *Refinements,
    orig_gid: Gid,
    branches: []const ?State,
    branch_gids: []const ?Gid,
    merged: *Merged,
    copied_from_branch: *std.AutoHashMap(Gid, void),
    base_len: Gid,
) !void {
    return mergeCandidates(false, allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
}

/// mergePointerCandidates limited to targets worth carrying out of an early return.
/// At least one must exist (see anyPreservedCandidate).
fn mergePreservedCandidates(
    allocator: std.mem.Allocator,
    refinements: *Refinements,
    orig_gid: Gid,
    branches: []const ?State,
    branch_gids: []const ?Gid,
    merged: *Merged,
    copied_from_branch: *std.AutoHashMap(Gid, void),
    base_len: Gid,
) !void {
    return mergeCandidates(true, allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
}

fn mergeCandidates(
    comptime only_preserved: bool,
    allocator: std.mem.Allocator,
    refinements: *Refinements,
    orig_gid: Gid,
    branches: []const ?State,
    branch_gids: []const ?Gid,
    merged: *Merged,
    copied_from_branch: *std.AutoHashMap(Gid, void),
    base_len: Gid,
) !void {
    var members: std.ArrayListUnmanaged(Refinement.PointerInfo) = .empty;
    defer members.deinit(allocator);

    // On a path that leaves the block, its result still is the pointer that nothing was assigned to. Only the path knows
    // that: what it did assign, like the result of a remap, can still be unassigned in the merged table.
    const any_assigned = for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        const is_assigned = for (pointerCandidates(branch.refinements, gid)) |candidate| {
            if (only_preserved and !isPreservedCandidate(refinements, branch, candidate, base_len)) continue;
            if (!isUnassignedTarget(branch.refinements, candidate.to)) break true;
        } else false;
        if (is_assigned) break true;
    } else false;

    for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        try copied_from_branch.put(gid, {});
        try Refinement.collectReachableGids(branch.refinements.at(gid).*, branch.refinements, copied_from_branch);

        for (pointerCandidates(branch.refinements, gid)) |candidate| {
            if (only_preserved and !isPreservedCandidate(refinements, branch, candidate, base_len)) continue;
            if (any_assigned and isUnassignedTarget(branch.refinements, candidate.to)) continue;
            var member = candidate;
            inline for (Analyte.analyses) |Analysis| {
                if (@hasDecl(Analysis, "target_filled")) member.filled = member.filled or Analysis.target_filled(branch.refinements, candidate.to);
            }
            if (candidate.to >= base_len) {
                // Created inside the branch, so it needs a counterpart here.
                const shared_len = if (only_preserved) sharedWithReturn(refinements, branch) else base_len;
                member.to = try merged.copy(candidate.to, branch.refinements, refinements, shared_len);
            }
            // Targets that predate the branches can be candidates of several of them.
            try addCandidate(allocator, &members, member);
        }
    }

    // Reacquire: the copies above may have reallocated the table.
    const slot = refinements.at(orig_gid);
    const analyte = switch (slot.*) {
        inline .pointer, .pointer_union => |p| p.analyte,
        else => @panic("mergePointerCandidates: slot is not a pointer"),
    };
    const new_value: Refinement = if (members.items.len == 1)
        .{ .pointer = .{ .gid = orig_gid, .analyte = analyte, .info = members.items[0] } }
    else
        .{ .pointer_union = .{
            .gid = orig_gid,
            .analyte = analyte,
            .members = try allocator.dupe(Refinement.PointerInfo, members.items),
        } };
    if (slot.* == .pointer_union) allocator.free(slot.pointer_union.members);
    slot.* = new_value;
}

/// If one path can't tell the elements of an array apart, no path can after the merge.
fn collapseIfAnyBranchDid(refinements: *Refinements, orig_gid: Gid, branches: []const ?State, branch_gids: []const ?Gid) void {
    const collapsed = !refinements.at(orig_gid).@"struct".hasSeparateElements() or for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        const ref = branch.refinements.at(gid);
        if (ref.* == .@"struct" and ref.@"struct".is_array and !ref.@"struct".hasSeparateElements()) break true;
    } else false;
    if (!collapsed) return;

    collapseArray(refinements, orig_gid);
    for (branches, branch_gids) |branch_opt, gid_opt| {
        const branch = branch_opt orelse continue; // unreachable branch
        const gid = gid_opt orelse continue; // not present in this branch
        const ref = branch.refinements.at(gid);
        if (ref.* == .@"struct" and ref.@"struct".is_array) collapseArray(branch.refinements, gid);
    }
}

/// What a merge did so far
const Merged = struct {
    entities: std.AutoHashMap(Gid, void),
    /// The entities of the merged table that were copied from a branch. The merge goes on in the copy, where everything
    /// has another GID than in the branches. It must not be copied again because of that: in a ring, that would never end.
    copies: std.AutoHashMap(Gid, void),
    /// What was copied from each branch. Several pointers can lead to the same entity, and have to do that afterwards.
    /// If each got a copy, a list would grow with every merge.
    sources: std.AutoHashMap(*const Refinements, std.AutoHashMap(Gid, Gid)),

    fn init(allocator: std.mem.Allocator) Merged {
        return .{ .entities = .init(allocator), .copies = .init(allocator), .sources = .init(allocator) };
    }

    fn deinit(self: *Merged) void {
        var sources = self.sources.valueIterator();
        while (sources.next()) |copied| copied.deinit();
        self.sources.deinit();
        self.entities.deinit();
        self.copies.deinit();
    }

    /// Like `Refinement.copyValuePreservingPointerTargets`, but copies an entity only once
    fn copy(self: *Merged, gid: Gid, noalias branch: *Refinements, noalias refinements: *Refinements, shared_len: Gid) !Gid {
        const entry = try self.sources.getOrPut(branch);
        if (!entry.found_existing) entry.value_ptr.* = .init(self.sources.allocator);
        const first_new: Gid = @intCast(refinements.list.items.len);
        const copied_gid = try Refinement.copyValuePreservingPointerTargetsMapped(gid, branch, refinements, shared_len, entry.value_ptr);
        for (first_new..refinements.list.items.len) |new_gid| try self.copies.put(@intCast(new_gid), {});
        return copied_gid;
    }
};

fn mergeRefinementRecursive(
    comptime merge_tag: anytype,
    allocator: std.mem.Allocator,
    ctx: *Context,
    refinements: *Refinements,
    orig_gid: Gid,
    branches: []const ?State,
    branch_gids: []?Gid,
    merged: *Merged,
    copied_from_branch: *std.AutoHashMap(Gid, void),
    base_len: Gid,
) !void {
    // Skip if we've already merged this entity
    if (merged.entities.contains(orig_gid)) return;
    try merged.entities.put(orig_gid, {});

    // Call each analyzer's merge for this node
    inline for (Analyte.analyses) |Analysis| {
        if (@hasDecl(Analysis, "merge")) {
            try Analysis.merge(
                ctx,
                merge_tag,
                refinements,
                orig_gid,
                branches,
                branch_gids,
            );
        }
    }

    // Recurse into children based on refinement type
    const orig_ref = refinements.at(orig_gid);
    switch (orig_ref.*) {
        // Pointer branches describe possible pointer values, not alternate states of one
        // pointee. Preserve disagreeing values as a pointer union so later operations can
        // validate or apply themselves to every provenance source.
        .pointer => |p| {
            for (branches, branch_gids) |branch_opt, gid_opt| {
                const branch = branch_opt orelse continue;
                const gid = gid_opt orelse continue;
                const branch_ref = branch.refinements.at(gid).*;
                if (branch_ref != .pointer_union) continue;
                if (merge_tag != .early_return) {
                    return mergePointerCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
                }
                // Early returns mix real payloads with error-path placeholders, which
                // are not candidates. Keep what each path really holds; if no path holds
                // a tracked allocation, keep the first union.
                if (anyPreservedCandidate(refinements, branches, branch_gids, base_len)) {
                    return mergePreservedCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
                }
                try copied_from_branch.put(gid, {});
                try Refinement.collectReachableGids(branch_ref, branch.refinements, copied_from_branch);
                try Refinement.copyToSlotSharing(orig_gid, branch_ref, branch.refinements, refinements, sharedWithReturn(refinements, branch));
                return;
            }

            var first_target: ?Gid = null;
            var first_refinements: *Refinements = undefined; // set together with first_target
            var all_same = true;
            var all_empty = true;
            var all_whole = true;
            // Each path has the same type, so if one sees the target as several elements, all do
            var raw_bytes: ?Refinement.RawBytes = null;
            var common_len: ?usize = null; // unless every path has the same length
            var member_count: usize = 0;
            for (branches, branch_gids) |branch_opt, gid_opt| {
                const branch = branch_opt orelse continue;
                const gid = gid_opt orelse continue;
                const branch_ref = branch.refinements.at(gid).*;
                if (branch_ref != .pointer) @panic("pointer merge branch did not contain a pointer");
                if (member_count == 0) common_len = branch_ref.pointer.info.len;
                if (common_len != branch_ref.pointer.info.len) common_len = null;
                member_count += 1;
                if (!branch_ref.pointer.info.empty) all_empty = false;
                if (!branch_ref.pointer.info.whole) all_whole = false;
                if (branch_ref.pointer.info.raw_bytes) |view| raw_bytes = view;
                if (first_target) |target| {
                    // Entities that branches created can have the same GID and still differ
                    const is_shared = target == branch_ref.pointer.info.to and
                        (target < base_len or first_refinements.hasSameState(target, branch.refinements, target));
                    if (!is_shared) all_same = false;
                } else {
                    first_target = branch_ref.pointer.info.to;
                    first_refinements = branch.refinements;
                }
            }

            if (member_count == 0) return;
            refinements.at(orig_gid).pointer.info.empty = all_empty;
            refinements.at(orig_gid).pointer.info.len = common_len;
            refinements.at(orig_gid).pointer.info.whole = all_whole;
            refinements.at(orig_gid).pointer.info.raw_bytes = raw_bytes;
            refinements.at(orig_gid).pointer.info.filled = false; // only for one of several values
            if (all_same) {
                const target = first_target.?;
                if (target == p.info.to) {
                    // The pointer value itself is unchanged, but the pointed-to
                    // slot may have diverged through stores in the branches.
                    followBranchGids(.pointer, branches, branch_gids);
                    try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, target, branches, branch_gids, merged, copied_from_branch, base_len);
                    return;
                }

                const first_branch = for (branches, branch_gids) |branch_opt, gid_opt| {
                    if (branch_opt) |branch| {
                        if (gid_opt != null) break branch;
                    }
                } else unreachable;
                const copied_target = if (target < base_len)
                    target
                else blk: {
                    const source = first_branch.refinements.at(target).*;
                    try copied_from_branch.put(target, {});
                    try Refinement.collectReachableGids(source, first_branch.refinements, copied_from_branch);
                    const shared_len = if (merge_tag == .early_return) sharedWithReturn(refinements, first_branch) else base_len;
                    break :blk try merged.copy(target, first_branch.refinements, refinements, shared_len);
                };
                refinements.at(orig_gid).pointer.info.to = copied_target;
                return;
            }

            // An early-return merge combines a reachable successful payload with an
            // error-path placeholder. It is not a runtime pointer selection: preserve
            // the existing structural payload merge so the successful return shape
            // remains available to the caller.
            if (merge_tag == .early_return) {
                // Paths that hand back different allocations are a real selection.
                if (anyPreservedCandidate(refinements, branches, branch_gids, base_len)) {
                    return mergePreservedCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
                }
                for (branches, branch_gids) |branch_opt, gid_opt| {
                    const branch = branch_opt orelse continue;
                    const gid = gid_opt orelse continue;
                    try copied_from_branch.put(gid, {});
                    try Refinement.collectReachableGids(branch.refinements.at(gid).*, branch.refinements, copied_from_branch);
                }
                followBranchGids(.pointer, branches, branch_gids);
                try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, p.info.to, branches, branch_gids, merged, copied_from_branch, base_len);
                return;
            }

            try mergePointerCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
        },
        .pointer_union => |p| {
            var changed = false;
            for (branches, branch_gids) |branch_opt, gid_opt| {
                const branch = branch_opt orelse continue;
                const gid = gid_opt orelse continue;
                if (!samePointerTargets(p.members, pointerCandidates(branch.refinements, gid))) changed = true;
            }
            if (changed) {
                // See the .pointer case for early returns.
                if (merge_tag == .early_return and anyPreservedCandidate(refinements, branches, branch_gids, base_len)) {
                    return mergePreservedCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
                }
                return mergePointerCandidates(allocator, refinements, orig_gid, branches, branch_gids, merged, copied_from_branch, base_len);
            }

            // The pointer value is unchanged, but branches may have written through it.
            for (branches, branch_gids) |branch_opt, gid_opt| {
                const branch = branch_opt orelse continue; // unreachable branch
                const gid = gid_opt orelse continue; // not present in this branch
                for (p.members, pointerCandidates(branch.refinements, gid)) |*member, candidate| {
                    member.filled = member.filled and candidate.filled;
                    member.whole = member.whole and candidate.whole;
                }
            }
            // Merging a target can grow the table, so don't hold on to the members.
            const members = try allocator.dupe(Refinement.PointerInfo, p.members);
            defer allocator.free(members);
            const target_gids = try allocator.alloc(?Gid, branches.len);
            defer allocator.free(target_gids);
            for (members) |member| {
                for (branch_gids, target_gids) |gid_opt, *target_gid| {
                    target_gid.* = if (gid_opt == null) null else member.to;
                }
                try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, member.to, branches, target_gids, merged, copied_from_branch, base_len);
            }
        },
        // For optional/errorunion: follow .to in all branches
        // Types always match when following the same structural path
        // If branch exists, gid exists (they're always in sync)
        inline .optional, .errorunion => |*data, tag| {
            // Decide which branches hold a payload before branch_gids moves on to it.
            const payload_gids = try allocator.dupe(?Gid, branch_gids);
            defer allocator.free(payload_gids);
            dropAbsentPayloads(branches, payload_gids);

            followBranchGids(tag, branches, branch_gids);

            // Check if branches have a consistent different .to than parent
            // This happens when stores update the container's inner reference
            var consistent_inner: ?Gid = null;
            var all_same = true;
            var first_branch: ?State = null;
            for (branches, branch_gids) |branch_opt, gid_opt| {
                const gid = gid_opt orelse continue;
                if (first_branch == null) {
                    first_branch = branch_opt;
                }
                if (consistent_inner) |prev| {
                    if (prev != gid) {
                        all_same = false;
                        break;
                    }
                } else {
                    consistent_inner = gid;
                }
            }

            // If all branches point to a different inner, copy to parent if needed and update.
            // If branches disagree, recurse into the parent's existing child so the
            // disagreement is merged structurally instead of selecting a winner branch.
            const inner_to_merge = if (merged.copies.contains(data.to))
                data.to
            else if (all_same and consistent_inner != null and consistent_inner.? != data.to) blk: {
                const branch_inner = consistent_inner.?;
                const branch_ref = first_branch.?.refinements;
                const src_ref = branch_ref.at(branch_inner).*;
                // Track source entities as copied before copyTo
                try copied_from_branch.put(branch_inner, {});
                try Refinement.collectReachableGids(src_ref, branch_ref, copied_from_branch);
                // What the value points to stays the same if both tables have it
                const shared_len = if (merge_tag == .early_return) sharedWithReturn(refinements, first_branch.?) else base_len;
                const copied_gid = try merged.copy(branch_inner, branch_ref, refinements, shared_len);
                // Re-fetch the refinement after copyTo (may have reallocated)
                switch (refinements.at(orig_gid).*) {
                    .optional => |*o| o.to = copied_gid,
                    .errorunion => |*e| e.to = copied_gid,
                    else => unreachable,
                }
                break :blk copied_gid;
            } else if (!all_same and merge_tag == .early_return) blk: {
                var selected: ?struct { gid: Gid, refinements: *Refinements, shared_len: Gid } = null;
                for (branches, branch_gids) |branch_opt, gid_opt| {
                    const branch = branch_opt orelse continue;
                    const gid = gid_opt orelse continue;
                    if (gid == data.to) continue;
                    const shared_len = sharedWithReturn(refinements, branch);
                    if (!Refinement.pointerTargetsExistInDestination(gid, branch.refinements, shared_len)) continue;
                    if (!splatPreserveEarlyReturnPayload(branch.refinements, gid)) continue;
                    selected = .{ .gid = gid, .refinements = branch.refinements, .shared_len = shared_len };
                    break;
                }
                const chosen = selected orelse break :blk data.to;
                const src_ref = chosen.refinements.at(chosen.gid).*;
                try copied_from_branch.put(chosen.gid, {});
                try Refinement.collectReachableGids(src_ref, chosen.refinements, copied_from_branch);
                const copied_gid = try merged.copy(chosen.gid, chosen.refinements, refinements, chosen.shared_len);
                switch (refinements.at(orig_gid).*) {
                    .optional => |*o| o.to = copied_gid,
                    .errorunion => |*e| e.to = copied_gid,
                    else => unreachable,
                }
                break :blk copied_gid;
            } else blk: {
                break :blk data.to;
            };

            for (payload_gids, branch_gids) |payload_gid, *branch_gid| {
                if (payload_gid == null) branch_gid.* = null;
            }
            try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, inner_to_merge, branches, branch_gids, merged, copied_from_branch, base_len);
        },
        .@"struct" => {
            if (refinements.at(orig_gid).@"struct".is_array) collapseIfAnyBranchDid(refinements, orig_gid, branches, branch_gids);
            const s = refinements.at(orig_gid).@"struct";
            // Need separate array for struct fields since we recurse multiple times
            const field_gids = try allocator.alloc(?Gid, branches.len);
            defer allocator.free(field_gids);
            // Paths that disagree on an iterator's progress leave it partly advanced.
            var iteration: ?Refinements.Refinement.Iteration = null;
            for (branches, branch_gids) |branch_opt, branch_gid_opt| {
                const branch = branch_opt orelse continue; // unreachable branch
                const branch_gid = branch_gid_opt orelse continue; // absent in this branch
                const branch_ref = branch.refinements.at(branch_gid);
                if (branch_ref.* != .@"struct") continue;
                const branch_iteration = branch_ref.@"struct".iteration;
                const agreed = iteration orelse branch_iteration;
                iteration = if (std.meta.eql(agreed, branch_iteration)) agreed else .repeated;
            }
            if (iteration) |merged_iteration| refinements.at(orig_gid).@"struct".iteration = merged_iteration;
            for (s.fields, 0..) |field_idx, field_i| {
                for (branches, branch_gids, 0..) |branch_opt, branch_gid_opt, i| {
                    const branch = branch_opt orelse {
                        field_gids[i] = null;
                        continue;
                    };
                    const branch_gid = branch_gid_opt orelse {
                        field_gids[i] = null;
                        continue;
                    };
                    const branch_ref = branch.refinements.at(branch_gid).*;
                    if (std.meta.activeTag(branch_ref) != .@"struct") {
                        field_gids[i] = null;
                        continue;
                    }
                    field_gids[i] = branch_ref.@"struct".fields[field_i];
                }
                try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, field_idx, branches, field_gids, merged, copied_from_branch, base_len);
            }
        },
        .hashmap => |h| {
            const metadata_gids = try allocator.alloc(?Gid, branches.len);
            defer allocator.free(metadata_gids);
            for (branches, branch_gids, 0..) |branch_opt, branch_gid_opt, i| {
                const branch = branch_opt orelse {
                    metadata_gids[i] = null;
                    continue;
                };
                const branch_gid = branch_gid_opt orelse {
                    metadata_gids[i] = null;
                    continue;
                };
                const branch_ref = branch.refinements.at(branch_gid).*;
                metadata_gids[i] = if (branch_ref == .hashmap) branch_ref.hashmap.metadata_gid else null;
            }
            try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, h.metadata_gid, branches, metadata_gids, merged, copied_from_branch, base_len);
            try mergeHashMapEntries(allocator, refinements, orig_gid, branches, branch_gids, copied_from_branch);
        },
        .@"union" => |u| {
            // Need separate array for union fields since we recurse multiple times
            const field_gids = try allocator.alloc(?Gid, branches.len);
            defer allocator.free(field_gids);
            for (u.fields, 0..) |field_opt, field_i| {
                // Build branch GIDs for this field
                for (branches, branch_gids, 0..) |branch_opt, branch_gid_opt, i| {
                    const branch = branch_opt orelse {
                        field_gids[i] = null;
                        continue;
                    };
                    const branch_gid = branch_gid_opt orelse {
                        field_gids[i] = null;
                        continue;
                    };
                    const branch_ref = branch.refinements.at(branch_gid).*;
                    if (std.meta.activeTag(branch_ref) != .@"union") {
                        field_gids[i] = null;
                        continue;
                    }
                    field_gids[i] = branch_ref.@"union".fields[field_i];
                }

                // Get or create field entity in original
                const field_idx = if (field_opt) |idx|
                    idx
                else blk: {
                    // Original field is null - find first branch with populated field and copy structure
                    for (branches, field_gids) |branch_opt, branch_field_gid_opt| {
                        const branch = branch_opt orelse continue;
                        const branch_field_gid = branch_field_gid_opt orelse continue;
                        // Track source entities as copied before copyTo
                        const branch_field_ref = branch.refinements.at(branch_field_gid).*;
                        try copied_from_branch.put(branch_field_gid, {});
                        try Refinement.collectReachableGids(branch_field_ref, branch.refinements, copied_from_branch);
                        // Cross-table copy: use Refinement.copyTo which properly handles
                        // pointer .to fields by recursively copying pointees
                        const new_idx = try Refinement.copyTo(branch_field_ref, branch.refinements, refinements);
                        // NOTE: copyTo may reallocate, so re-fetch the union's fields pointer
                        refinements.at(orig_gid).@"union".fields[field_i] = new_idx;
                        break :blk new_idx;
                    }
                    // No branch has this field populated - skip
                    continue;
                };

                try mergeRefinementRecursive(merge_tag, allocator, ctx, refinements, field_idx, branches, field_gids, merged, copied_from_branch, base_len);
            }
        },
        else => {},
    }
}

/// HashMap contents are an entry set, not independent key and value slots.
/// Every reachable branch contributes entries appended after the parent entry
/// prefix. Existing entries are shared by branch clones and retained once.
fn mergeHashMapEntries(
    allocator: std.mem.Allocator,
    refinements: *Refinements,
    orig_gid: Gid,
    branches: []const ?State,
    branch_gids: []const ?Gid,
    copied_from_branch: *std.AutoHashMap(Gid, void),
) !void {
    const original = refinements.at(orig_gid);
    if (original.* != .hashmap) @panic("mergeHashMapEntries target is not hashmap");
    const original_entries = original.hashmap.entries;

    var entries: std.ArrayListUnmanaged(Refinements.Refinement.HashMapRef.Entry) = .empty;
    errdefer entries.deinit(allocator);
    try entries.appendSlice(allocator, original_entries);

    for (branches, branch_gids) |branch_opt, branch_gid_opt| {
        const branch = branch_opt orelse continue;
        const branch_gid = branch_gid_opt orelse continue;
        const branch_ref = branch.refinements.at(branch_gid);
        if (branch_ref.* != .hashmap) continue;

        // Branches start as clones of the parent. Only their suffix represents
        // entries added on that path; preserve the shared prefix once.
        const start = @min(original_entries.len, branch_ref.hashmap.entries.len);
        for (branch_ref.hashmap.entries[start..]) |entry| {
            const key_ref = branch.refinements.at(entry.key).*;
            const value_ref = branch.refinements.at(entry.value).*;
            try copied_from_branch.put(entry.key, {});
            try Refinements.Refinement.collectReachableGids(key_ref, branch.refinements, copied_from_branch);
            try copied_from_branch.put(entry.value, {});
            try Refinements.Refinement.collectReachableGids(value_ref, branch.refinements, copied_from_branch);
            try entries.append(allocator, .{
                .key = try Refinements.Refinement.copyTo(key_ref, branch.refinements, refinements),
                .value = try Refinements.Refinement.copyTo(value_ref, branch.refinements, refinements),
            });
        }
    }

    const merged_entries = try entries.toOwnedSlice(allocator);
    const destination = refinements.at(orig_gid);
    allocator.free(destination.hashmap.entries);
    destination.hashmap.entries = merged_entries;
}

// Tests

/// Test helper to create a State for testing.
/// Context owns nothing - refinements are passed separately.
fn testState(ctx: *Context, results: []Inst, refinements: *Refinements) State {
    return .{
        .ctx = ctx,
        .results = results,
        .refinements = refinements,
        .return_gid = 0,
    };
}

fn makeRegion(refinements: *Refinements, gid: Gid) Gid {
    refinements.at(gid).setMultiplicity(.region);
    return gid;
}

fn appendHashMapTestEntry(refinements: *Refinements, map_gid: Gid) !void {
    const key_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const value_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const map = refinements.at(map_gid);
    const entries = try refinements.list.allocator.realloc(map.hashmap.entries, map.hashmap.entries.len + 1);
    entries[entries.len - 1] = .{ .key = key_gid, .value = value_gid };
    map.hashmap.entries = entries;
}

/// Test getName function that maps name IDs to strings for tests
fn testGetName(id: u32) []const u8 {
    return switch (id) {
        1 => "my_var",
        2 => "my_val",
        3 => "param",
        4 => "foo",
        else => "unknown",
    };
}

test "dbg_var_ptr sets name on target instruction" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    ctx.getName = &testGetName;
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // First alloc to create a pointer
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try std.testing.expect(results[1].name_id == null);

    // dbg_var_ptr should set the name_id on the target instruction
    try Inst.apply(state, 2, .{ .dbg_var_ptr = .{ .ptr = 1, .name_id = 1 } });

    try std.testing.expectEqual(@as(u32, 1), results[1].name_id.?);
}

test "dbg_var_ptr with null ptr does nothing" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    ctx.getName = &testGetName;
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // dbg_var_ptr with null ptr should not crash
    try Inst.apply(state, 1, .{ .dbg_var_ptr = .{ .ptr = null, .name_id = 1 } });
}

test "arg shares eidx from caller (global refinements)" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    ctx.getName = &testGetName;

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // With global refinements, the caller's entity is already in refinements
    const arg_gid = try refinements.appendEntity(.{ .scalar = .{} });

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // arg should share the entity (same gid), not copy
    // With unified args, Arg.value is now a Gid directly
    try Inst.apply(state, 0, .{ .arg = .{ .value = arg_gid, .name_id = 3 } });

    // Should have the same gid as the caller's entity
    try std.testing.expectEqual(arg_gid, results[0].refinement.?);
    // name_id is in the inst_tag
    try std.testing.expectEqual(@as(u32, 3), results[0].inst_tag.?.arg.name_id);
}

test "br valueCopies source refinement into block" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a block at index 0
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .scalar = .{} } } });

    // Create a value at index 1
    _ = try Inst.clobberInst(&refinements, &results, 1, .{ .scalar = .{} });
    const src_gid = results[1].refinement.?;

    // br should value-copy the source refinement into the block
    try Inst.apply(state, 2, .{ .br = .{ .block = 0, .src = .{ .inst = 1 } } });

    // Block should now hold a copied value, not the original entity
    try std.testing.expect(results[0].refinement.? != src_gid);
}

test "dbg_stmt does nothing" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // dbg_stmt should not crash and should set void refinement
    try Inst.apply(state, 0, .{ .dbg_stmt = .{ .line = 10, .column = 5 } });

    try std.testing.expect(results[0].refinement != null);
    try std.testing.expectEqual(.void, std.meta.activeTag(refinements.at(results[0].refinement.?).*));
}

test "optional_payload extracts inner value from optional" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create an optional with a scalar inside, marked as non-null (checked)
    const inner_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const opt_gid = try refinements.appendEntity(.{ .optional = .{
        .analyte = .{ .null_safety = .{ .non_null = .{
            .function = "test",
            .file = "test.zig",
            .line = 1,
        } } },
        .to = inner_gid,
    } });
    results[0].refinement = opt_gid;

    // optional_payload should extract the inner value
    try Inst.apply(state, 1, .{ .optional_payload = .{ .src = .{ .inst = 0 } } });

    // Result should be a value-copy of the inner scalar
    try std.testing.expect(results[1].refinement.? != inner_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "unwrap_errunion_payload extracts payload from error union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create an error union with a scalar payload
    const payload_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        },
    } });
    const eu_gid = try refinements.appendEntity(.{ .errorunion = .{ .to = payload_gid } });
    results[0].refinement = eu_gid;

    // unwrap_errunion_payload should extract the payload
    try Inst.apply(state, 1, .{ .unwrap_errunion_payload = .{ .src = .{ .inst = 0 } } });

    // Result should be a value-copy of the payload
    try std.testing.expect(results[1].refinement.? != payload_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "unwrap_errunion_payload errors on error path payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const payload_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .memory_safety = .{ .error_stub = {} } },
    } });
    const eu_gid = try refinements.appendEntity(.{ .errorunion = .{ .to = payload_gid } });
    results[0].refinement = eu_gid;

    const result = Inst.apply(state, 1, .{ .unwrap_errunion_payload = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectError(error.ErrorUnionUnwrap, result);
}

test "struct_field_val valueCopies field" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const field_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        },
    } });
    const fields = try allocator.alloc(Gid, 1);
    fields[0] = field_gid;
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .type_id = 0 } });
    results[0].refinement = struct_gid;

    try Inst.apply(state, 1, .{ .struct_field_val = .{
        .operand = 0,
        .field_index = 0,
        .ty = .{ .scalar = .{} },
    } });

    try std.testing.expect(results[1].refinement.? != field_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "aggregate_init preserves tracked interned allocator identity" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .allocator = .{ .type_id = 517906155 } }, .loc = .{}, .children = .{ .scalar = {} } },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 0, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .allocator = .{ .type_id = 2705 } }} } },
        .elements = &.{.{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } }},
    } });

    const struct_gid = results[0].refinement.?;
    const field_gid = refinements.at(struct_gid).@"struct".fields[0];
    try std.testing.expectEqual(@as(u32, 517906155), refinements.at(field_gid).allocator.type_id);
}

test "aggregate_init pointer field shares source target" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const pointer_ty: Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 1, .{ .aggregate_init = .{
        .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{pointer_ty} } },
        .elements = &.{.{ .inst = 0 }},
    } });

    const source_pointer_gid = results[0].refinement.?;
    const aggregate_gid = results[1].refinement.?;
    const field_gid = refinements.at(aggregate_gid).@"struct".fields[0];
    try std.testing.expectEqual(
        refinements.at(source_pointer_gid).pointer.info.to,
        refinements.at(field_gid).pointer.info.to,
    );
}

test "privileged hashmap value copies preserve canonical identity and storage slots" {
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();

    const map_gid = try refinements.appendEntity(try typeToRefinement(
        .{ .hashmap = .{ .type_id = 1234 } },
        &refinements,
    ));
    const map = refinements.at(map_gid).hashmap;

    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(map.metadata_gid).*));
    try std.testing.expectEqual(.region, refinements.at(map.metadata_gid).scalar.multiplicity);
    try std.testing.expectEqual(@as(usize, 0), map.entries.len);
    try std.testing.expectEqual(map_gid, try refinements.valueCopy(map_gid));
}

test "cond_br merge retains every branch-added hashmap entry" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const map_gid = try refinements.appendEntity(try typeToRefinement(
        .{ .hashmap = .{ .type_id = 1 } },
        &refinements,
    ));
    try appendHashMapTestEntry(&refinements, map_gid);

    var true_refinements = try refinements.clone(allocator);
    defer true_refinements.deinit();
    var false_refinements = try refinements.clone(allocator);
    defer false_refinements.deinit();
    try appendHashMapTestEntry(&true_refinements, map_gid);
    try appendHashMapTestEntry(&false_refinements, map_gid);

    var results = [_]Inst{.{ .refinement = map_gid }};
    var true_results = results;
    var false_results = results;
    const branches = [_]State{
        testState(&ctx, &true_results, &true_refinements),
        testState(&ctx, &false_results, &false_refinements),
    };

    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);

    const entries = refinements.at(map_gid).hashmap.entries;
    try std.testing.expectEqual(@as(usize, 3), entries.len);
    for (entries) |entry| {
        try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(entry.key).*));
        try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(entry.value).*));
    }
}

test "merge keeps that one branch advanced a hashmap iterator" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const iterator_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = &.{}, .type_id = 1 } });

    var true_refinements = try refinements.clone(allocator);
    defer true_refinements.deinit();
    var false_refinements = try refinements.clone(allocator);
    defer false_refinements.deinit();
    false_refinements.at(iterator_gid).@"struct".iteration = .repeated;

    var results = [_]Inst{.{ .refinement = iterator_gid }};
    var true_results = results;
    var false_results = results;
    const branches = [_]State{
        testState(&ctx, &true_results, &true_refinements),
        testState(&ctx, &false_results, &false_refinements),
    };

    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try std.testing.expect(refinements.at(iterator_gid).@"struct".iteration == .repeated);
}

test "storing a hashmap iterator replaces its progress" {
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();
    const old = try refinements.appendEntity(.{ .@"struct" = .{ .fields = &.{}, .type_id = 1, .iteration = .repeated } });
    const new = try refinements.appendEntity(.{ .@"struct" = .{ .fields = &.{}, .type_id = 1 } });

    updateFieldReferences(&refinements, old, new);
    try std.testing.expect(refinements.at(old).@"struct".iteration == .not_started);
}

test "switch_br merge retains every reachable hashmap entry" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const map_gid = try refinements.appendEntity(try typeToRefinement(
        .{ .hashmap = .{ .type_id = 1 } },
        &refinements,
    ));
    try appendHashMapTestEntry(&refinements, map_gid);

    var case_a_refinements = try refinements.clone(allocator);
    defer case_a_refinements.deinit();
    var case_b_refinements = try refinements.clone(allocator);
    defer case_b_refinements.deinit();
    var case_c_refinements = try refinements.clone(allocator);
    defer case_c_refinements.deinit();
    try appendHashMapTestEntry(&case_a_refinements, map_gid);
    try appendHashMapTestEntry(&case_b_refinements, map_gid);
    try appendHashMapTestEntry(&case_c_refinements, map_gid);

    var results = [_]Inst{.{ .refinement = map_gid }};
    var case_a_results = results;
    var case_b_results = results;
    var case_c_results = results;
    const branches = [_]State{
        testState(&ctx, &case_a_results, &case_a_refinements),
        testState(&ctx, &case_b_results, &case_b_refinements),
        testState(&ctx, &case_c_results, &case_c_refinements),
    };

    try splatMerge(.switch_br, &results, &ctx, &refinements, &branches, null, null, null);

    const entries = refinements.at(map_gid).hashmap.entries;
    try std.testing.expectEqual(@as(usize, 4), entries.len);
    for (entries) |entry| {
        try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(entry.key).*));
        try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(entry.value).*));
    }
}

test "store struct preserves allocator field identity" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .allocator = .{ .type_id = 517906155 } }, .loc = .{}, .children = .{ .scalar = {} } },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const struct_ty: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .allocator = .{ .type_id = 2705 } }} } };
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = struct_ty } });
    try Inst.apply(state, 1, .{ .aggregate_init = .{
        .ty = struct_ty,
        .elements = &.{.{ .interned = .{ .ip_idx = 1, .ty = .{ .scalar = .{} } } }},
    } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 0 } } });

    const loaded_struct_gid = results[3].refinement.?;
    const loaded_field_gid = refinements.at(loaded_struct_gid).@"struct".fields[0];
    try std.testing.expectEqual(@as(u32, 517906155), refinements.at(loaded_field_gid).allocator.type_id);
}

test "store allocator through struct field pointer updates parent field identity" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 517906155 } });
    results[0].refinement = allocator_gid;

    const struct_ty: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{.{ .allocator = .{ .type_id = 2705 } }} } };
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = struct_ty } });
    try Inst.apply(state, 2, .{ .struct_field_ptr = .{
        .base = .{ .inst = 1 },
        .field_index = 0,
        .ty = .{ .pointer = .{ .to = &.{ .allocator = .{ .type_id = 2705 } } } },
        .type_id = 100,
    } });
    try Inst.apply(state, 3, .{ .store = .{ .ptr = .{ .inst = 2 }, .src = .{ .inst = 0 } } });

    const struct_gid = refinements.at(results[1].refinement.?).pointer.info.to;
    try std.testing.expectEqual(allocator_gid, refinements.at(struct_gid).@"struct".fields[0]);
}

test "wrap_optional valueCopies inst payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const payload_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        },
    } });
    results[0].refinement = payload_gid;

    try Inst.apply(state, 1, .{ .wrap_optional = .{
        .src = .{ .inst = 0 },
        .ty = .{ .optional = .{ .to = &.{ .scalar = .{} } } },
    } });

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.optional, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.optional.to != payload_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(result_ref.optional.to).*));
}

test "wrap_errunion_payload valueCopies inst payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const payload_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        },
    } });
    results[0].refinement = payload_gid;

    try Inst.apply(state, 1, .{ .wrap_errunion_payload = .{
        .src = .{ .inst = 0 },
        .ty = .{ .errorunion = .{ .to = &.{ .scalar = .{} } } },
    } });

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.errorunion, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.errorunion.to != payload_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(result_ref.errorunion.to).*));
}

test "wrap_optional valueCopies tracked global payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const global_gid = try refinements.appendEntity(.{ .scalar = .{} });
    splatInitInterned(&refinements, global_gid);
    try refinements.global_map.put(42, global_gid);

    try Inst.apply(state, 0, .{ .wrap_optional = .{
        .src = .{ .interned = .{ .ip_idx = 42, .ty = .{ .scalar = .{} } } },
        .ty = .{ .optional = .{ .to = &.{ .scalar = .{} } } },
    } });

    const result_gid = results[0].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.optional, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.optional.to != global_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(result_ref.optional.to).*));
}

test "wrap_errunion_payload valueCopies tracked global payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const global_gid = try refinements.appendEntity(.{ .scalar = .{} });
    splatInitInterned(&refinements, global_gid);
    try refinements.global_map.put(43, global_gid);

    try Inst.apply(state, 0, .{ .wrap_errunion_payload = .{
        .src = .{ .interned = .{ .ip_idx = 43, .ty = .{ .scalar = .{} } } },
        .ty = .{ .errorunion = .{ .to = &.{ .scalar = .{} } } },
    } });

    const result_gid = results[0].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.errorunion, std.meta.activeTag(result_ref.*));
    try std.testing.expect(result_ref.errorunion.to != global_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(result_ref.errorunion.to).*));
}

test "Simple tags produce scalar" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [6]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // BinOp and UnOp tags should produce scalar refinements
    // Use interned source (comptime constant) as dummy operands
    const dummy_src = Src{ .interned = .{ .ip_idx = 0, .ty = .{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .bit_and = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 1, .{ .cmp_eq = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 2, .{ .cmp_gt = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 3, .{ .cmp_lte = .{ .lhs = dummy_src, .rhs = dummy_src } });
    try Inst.apply(state, 4, .{ .ctz = .{ .src = dummy_src } });
    try Inst.apply(state, 5, .{ .sub = .{ .lhs = dummy_src, .rhs = dummy_src } });

    for (0..6) |i| {
        try std.testing.expect(results[i].refinement != null);
        try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[i].refinement.?).*));
    }
    refinements.testValid(0);
}

test "block creates refinement based on type" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Block with scalar type
    try Inst.apply(state, 0, .{ .block = .{ .ty = .{ .scalar = .{} } } });
    try std.testing.expect(results[0].refinement != null);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[0].refinement.?).*));

    // Block with void type
    try Inst.apply(state, 1, .{ .block = .{ .ty = .{ .void = {} } } });
    try std.testing.expect(results[1].refinement != null);
    try std.testing.expectEqual(.void, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "unreach does nothing" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // unreach should set noreturn refinement
    try Inst.apply(state, 0, .{ .unreach = .{} });

    try std.testing.expect(results[0].refinement != null);
    try std.testing.expectEqual(.noreturn, std.meta.activeTag(refinements.at(results[0].refinement.?).*));
}

test "struct_field_ptr gets pointer to struct field" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a pointer to a struct with two scalar fields
    const field0_eidx = try refinements.appendEntity(.{ .scalar = .{} });
    const field1_eidx = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try allocator.alloc(Gid, 2);
    fields[0] = field0_eidx;
    fields[1] = field1_eidx;
    const struct_eidx = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 0,
    } });
    const ptr_eidx = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = struct_eidx } } });
    results[0].refinement = ptr_eidx;

    // struct_field_ptr should return pointer to field 1
    try Inst.apply(state, 1, .{ .struct_field_ptr = .{ .base = .{ .inst = 0 }, .field_index = 1, .ty = .{ .scalar = .{} } } });

    try std.testing.expect(results[1].refinement != null);
    const result_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    // The pointer should point to field 1
    try std.testing.expectEqual(field1_eidx, result_ref.pointer.info.to);
}

test "struct_field_val extracts field value from struct" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a struct with two scalar fields (both defined)
    const field0_eidx = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const field1_eidx = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const fields = try allocator.alloc(Gid, 2);
    fields[0] = field0_eidx;
    fields[1] = field1_eidx;
    const struct_eidx = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = fields,
        .type_id = 0,
    } });
    results[0].refinement = struct_eidx;

    // struct_field_val should extract field 0
    try Inst.apply(state, 1, .{ .struct_field_val = .{ .operand = 0, .field_index = 0, .ty = .{ .scalar = .{} } } });

    // Result should be a copied field value
    try std.testing.expect(results[1].refinement.? != field0_eidx);
}

test "set_union_tag updates union variant" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a union with two fields
    const field0_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const field1_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const fields = try allocator.alloc(?Gid, 2);
    fields[0] = field0_gid;
    fields[1] = field1_gid;
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .fields = fields,
        .type_id = 0,
    } });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = union_gid } } });
    results[0].refinement = ptr_gid;

    // set_union_tag should update the active variant
    try Inst.apply(state, 1, .{ .set_union_tag = .{ .ptr = .{ .inst = 0 }, .field_index = 1, .ty = .{ .scalar = .{} } } });

    // The union's active field should be set (field 1), others null
    const union_ref = refinements.at(union_gid);
    try std.testing.expect(union_ref.@"union".fields[0] == null);
    try std.testing.expect(union_ref.@"union".fields[1] != null);
}

test "get_union_tag produces scalar" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a union with an active variant
    const field_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{ .undefined_safety = .{ .defined = {} } },
    } });
    const fields = try allocator.alloc(?Gid, 1);
    fields[0] = field_gid;
    // Set up active_metas to mark the first variant as active
    const active_metas = try allocator.alloc(?core.Meta, 1);
    active_metas[0] = .{ .function = "test", .file = "test.zig", .line = 1, .column = 1 };
    const union_gid = try refinements.appendEntity(.{ .@"union" = .{
        .analyte = .{
            .undefined_safety = .{ .defined = {} },
            .variant_safety = .{ .active_metas = active_metas },
        },
        .fields = fields,
        .type_id = 0,
    } });
    results[0].refinement = union_gid;

    // get_union_tag should produce a scalar (the tag value)
    try Inst.apply(state, 1, .{ .get_union_tag = .{ .operand = 0 } });

    try std.testing.expect(results[1].refinement != null);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "union_init creates union with active variant" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a value to use as the init value
    const val_gid = try refinements.appendEntity(.{ .scalar = .{} });
    results[0].refinement = val_gid;

    // union_init should create a union with active variant set
    try Inst.apply(state, 1, .{ .union_init = .{
        .ty = .{ .@"union" = &.{ .type_id = 0, .variants = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } } } },
        .field_index = 1,
        .init = .{ .inst = 0 },
        .type_id = 0,
    } });

    try std.testing.expect(results[1].refinement != null);
    const union_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.@"union", std.meta.activeTag(union_ref.*));
    // Field 1 should be active (non-null), field 0 inactive (null)
    try std.testing.expect(union_ref.@"union".fields[0] == null);
    try std.testing.expect(union_ref.@"union".fields[1] != null);
    try std.testing.expect(union_ref.@"union".fields[1].? != val_gid);
}

test "union_init valueCopies tracked global payload" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const global_gid = try refinements.appendEntity(.{ .scalar = .{} });
    splatInitInterned(&refinements, global_gid);
    try refinements.global_map.put(44, global_gid);

    try Inst.apply(state, 0, .{ .union_init = .{
        .ty = .{ .@"union" = &.{ .type_id = 0, .variants = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } } } },
        .field_index = 0,
        .init = .{ .interned = .{ .ip_idx = 44, .ty = .{ .scalar = .{} } } },
        .type_id = 0,
    } });

    const union_ref = refinements.at(results[0].refinement.?);
    try std.testing.expectEqual(.@"union", std.meta.activeTag(union_ref.*));
    const active_gid = union_ref.@"union".fields[0].?;
    try std.testing.expect(active_gid != global_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(active_gid).*));
}

test "br valueCopies inst source into block result" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const src_gid = try refinements.appendEntity(.{ .scalar = .{
        .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        },
    } });
    results[0].refinement = src_gid;

    try Inst.apply(state, 1, .{ .br = .{
        .block = 1,
        .src = .{ .inst = 0 },
    } });

    try std.testing.expect(results[1].refinement.? != src_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
}

test "ret_safe with deeply nested type (3 levels) with early_returns" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // Pre-populate refinements to match the crash scenario (136 items)
    for (0..136) |_| {
        _ = try refinements.appendEntity(.{ .scalar = .{} });
    }

    // Create the return slot at the expected position
    const return_gid = try refinements.appendEntity(.{ .optional = .{ .to = 0 } }); // placeholder

    var results: [20]Inst = @splat(.{});

    // Set up early_returns to match the real scenario
    var early_returns: std.ArrayListUnmanaged(State) = .empty;
    defer {
        for (early_returns.items) |s| {
            s.refinements.deinit();
            allocator.destroy(s.refinements);
        }
        early_returns.deinit(allocator);
    }

    const state = State{
        .ctx = &ctx,
        .results = &results,
        .refinements = &refinements,
        .return_gid = return_gid,
        .early_returns = &early_returns,
    };

    // The type that causes the crash: 3 levels of nesting
    // .null -> .pointer -> .region -> .scalar
    const nested_type: Type = .{ .null = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };

    // Call ret_safe with the deeply nested type
    try Inst.apply(state, 0, .{ .ret_safe = .{
        .src = .{ .interned = .{ .ip_idx = 9999, .ty = nested_type } },
    } });

    // Verify early_returns has one entry with the cloned refinements
    try std.testing.expectEqual(@as(usize, 1), early_returns.items.len);

    // The cloned refinements should have the optional at return_gid
    const cloned = early_returns.items[0].refinements;
    const return_ref = cloned.at(return_gid);
    try std.testing.expectEqual(.optional, std.meta.activeTag(return_ref.*));
}

test "typeToRefinement on cloned table with 3-level nested type" {
    const allocator = std.testing.allocator;

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // Pre-populate refinements to match the crash scenario (136 items)
    for (0..136) |_| {
        _ = try refinements.appendEntity(.{ .scalar = .{} });
    }

    // Clone the refinements
    const cloned = try allocator.create(Refinements);
    cloned.* = try refinements.clone(allocator);
    defer {
        cloned.deinit();
        allocator.destroy(cloned);
    }

    // The type that causes the crash: 3 levels of nesting
    const nested_type: Type = .{ .null = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };

    // Call typeToRefinement directly on the cloned table
    const result = try typeToRefinement(nested_type, cloned);

    // Should return an optional
    try std.testing.expectEqual(.optional, std.meta.activeTag(result));
}

test "reallocation bug: assign typeToRefinement result to slot in same table" {
    const allocator = std.testing.allocator;

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    // Pre-populate to a size that will cause reallocation when 3 more items are added
    // ArrayList typically grows by doubling, so we want to be just under a power of 2
    for (0..126) |_| {
        _ = try refinements.appendEntity(.{ .scalar = .{} });
    }

    // Add a return slot
    const return_gid = try refinements.appendEntity(.{ .scalar = .{} });

    // Clone the refinements
    const cloned = try allocator.create(Refinements);
    cloned.* = try refinements.clone(allocator);
    defer {
        cloned.deinit();
        allocator.destroy(cloned);
    }

    // This pattern is what ret_safe does - and it's buggy!
    // The LHS (cloned.at(return_gid)) is evaluated first, returning a pointer.
    // Then typeToRefinement appends entities, potentially reallocating.
    // The pointer becomes dangling if reallocation occurred.
    const nested_type: Type = .{ .null = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };

    // This is the buggy pattern from ret_safe line 1051:
    // cloned.at(return_gid).* = try typeToRefinement(interned.ty, cloned);
    //
    // The fix is to evaluate typeToRefinement FIRST, then assign:
    const result = try typeToRefinement(nested_type, cloned);
    cloned.at(return_gid).* = result;

    // Should work now
    try std.testing.expectEqual(.optional, std.meta.activeTag(cloned.at(return_gid).*));
}

test "slice_ptr produces pointer to region (multi-item pointer)" {
    // This test verifies that slice_ptr extracts a pointer to the region,
    // not a pointer to a scalar. This is important because pointer arithmetic
    // (ptr_add) is only valid on multi-item pointers (pointer to region).
    // A slice is pointer -> region -> element, and slice.ptr should give
    // a pointer to the region (the [*]T part), not a pointer to a single element.
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create a slice structure: pointer -> region -> element (scalar)
    const element_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, element_gid);
    const slice_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = slice_gid;

    // slice_ptr should extract the pointer to the region
    try Inst.apply(state, 1, .{ .slice_ptr = .{ .slice = 0 } });

    // Verify result is a pointer
    try std.testing.expect(results[1].refinement != null);
    const result_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));

    // CRITICAL: The pointer must point to a REGION (multi-item pointer),
    // not to a scalar (single-item pointer). This allows ptr_add to work.
    const pointee_gid = result_ref.pointer.info.to;
    const pointee_ref = refinements.at(pointee_gid);
    try std.testing.expectEqual(.region, pointee_ref.getMultiplicity());

    // The region should point to the same element
    try std.testing.expectEqual(.region, pointee_ref.getMultiplicity());
    try std.testing.expectEqual(element_gid, pointee_gid);
}

test "bitcast of a constant has a value that the next cast can use" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const results = try Inst.make_results_list(allocator, 2);
    defer Inst.clear_results_list(results, allocator);
    const state = testState(&ctx, results, &refinements);

    try Inst.apply(state, 0, .{ .bitcast = .{ .src = .{ .interned = .{ .ip_idx = 125, .ty = .{ .scalar = .{} } } }, .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 1, .{ .intcast = .{ .src = .{ .inst = 0 } } });
    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
    refinements.testValid(0);
}

test "bitcast preserves existing region element refinement" {
    // Bitcast should preserve the underlying refinement graph, even if the Zig
    // destination type would view the pointer as a different region element type.
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create source: pointer → region → scalar (simulating [*]u8)
    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, scalar_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = ptr_gid;

    // Create destination type: pointer → region → struct with 2 scalar fields.
    // The refinement model should ignore that reinterpretation and preserve the
    // existing scalar element shape.
    const struct_type = Type{ .@"struct" = &.{
        .type_id = 1234,
        .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } },
        .multiplicity = .region,
        .is_packed = true,
    } };
    const ptr_type = Type{ .pointer = .{ .to = &struct_type } };

    // Bitcast from [*]u8 to [*]Struct view
    try Inst.apply(state, 1, .{ .bitcast = .{ .src = .{ .inst = 0 }, .ty = ptr_type } });

    // Result is a fresh pointer value.
    try std.testing.expect(results[1].refinement != null);
    try std.testing.expect(results[1].refinement.? != ptr_gid);
    const result_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));

    // It should still point to the same region.
    const result_region_ref = refinements.at(result_ref.pointer.info.to);
    try std.testing.expectEqual(.region, result_region_ref.getMultiplicity());
    try std.testing.expectEqual(region_gid, result_ref.pointer.info.to);

    // The region element refinement is preserved as-is.
    const elem_gid = result_ref.pointer.info.to;
    const elem_ref = refinements.at(elem_gid);
    try std.testing.expectEqual(.scalar, std.meta.activeTag(elem_ref.*));
    try std.testing.expectEqual(scalar_gid, elem_gid);
}

test "ptr_add on pointer to region returns pointer to same region" {
    // When doing pointer arithmetic (ptr + N) on a pointer to a region,
    // the result must still point to the SAME region entity.
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create: pointer → region → scalar
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = ptr_gid;

    // ptr_add should produce a fresh pointer to the same region
    try Inst.apply(state, 1, .{ .ptr_add = .{ .ptr = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    try std.testing.expect(result_gid != ptr_gid);
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(region_gid, result_ref.pointer.info.to);
}

test "raw_bytes pointer to single object supports byte-view pointer arithmetic" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const byte_view_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = scalar_gid,
        .raw_bytes = .readonly,
    } } });
    results[0].refinement = byte_view_gid;

    try Inst.apply(state, 1, .{ .array_to_slice = .{ .source = .{ .inst = 0 } } });
    const slice_ref = refinements.at(results[1].refinement.?);
    try std.testing.expect(slice_ref.pointer.analyte.undefined_safety != null);
    try Inst.apply(state, 2, .{ .slice_ptr = .{ .slice = 1 } });
    try Inst.apply(state, 3, .{ .ptr_add = .{ .ptr = .{ .inst = 2 }, .offset_is_zero = false } });

    const result_gid = results[3].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(scalar_gid, result_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, result_ref.pointer.info.raw_bytes.?);
    try std.testing.expectEqual(.single, refinements.at(scalar_gid).getMultiplicity());
}

test "raw_bytes pointer to single object supports byte-view element pointer" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const byte_view_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = scalar_gid,
        .raw_bytes = .readonly,
    } } });
    results[0].refinement = byte_view_gid;

    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(scalar_gid, result_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, result_ref.pointer.info.raw_bytes.?);
    try std.testing.expectEqual(.single, refinements.at(scalar_gid).getMultiplicity());
}

test "store and load preserve raw_bytes pointer view" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [5]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const byte_view_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = scalar_gid,
        .raw_bytes = .readonly,
    } } });
    results[0].refinement = byte_view_gid;

    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 0 } } });
    try Inst.apply(state, 3, .{ .load = .{ .ptr = .{ .inst = 1 } } });
    try Inst.apply(state, 4, .{ .ptr_add = .{ .ptr = .{ .inst = 3 }, .offset_is_zero = false } });

    const loaded_ref = refinements.at(results[3].refinement.?);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(loaded_ref.*));
    try std.testing.expectEqual(scalar_gid, loaded_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, loaded_ref.pointer.info.raw_bytes.?);

    const result_ref = refinements.at(results[4].refinement.?);
    try std.testing.expectEqual(scalar_gid, result_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, result_ref.pointer.info.raw_bytes.?);
}

test "slice preserves raw_bytes pointer view" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const byte_view_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = scalar_gid,
        .raw_bytes = .readonly,
    } } });
    results[0].refinement = byte_view_gid;

    try Inst.apply(state, 1, .{ .slice = .{
        .ty = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } },
        .ptr = .{ .inst = 0 },
    } });
    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 1 }, .offset_is_zero = false } });

    const sliced_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(scalar_gid, sliced_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, sliced_ref.pointer.info.raw_bytes.?);

    const result_ref = refinements.at(results[2].refinement.?);
    try std.testing.expectEqual(scalar_gid, result_ref.pointer.info.to);
    try std.testing.expectEqual(Refinements.Refinement.RawBytes.readonly, result_ref.pointer.info.raw_bytes.?);
}

test "ptr_sub on pointer to region returns pointer to same region" {
    // When doing pointer arithmetic (ptr - N) on a pointer to a region,
    // the result must still point to the SAME region entity.
    // ptr_sub should preserve the same region provenance. It does not prove
    // recovery of the allocation base.
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create: pointer → region → scalar
    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = ptr_gid;

    // ptr_sub should produce a fresh pointer to the same region
    try Inst.apply(state, 1, .{ .ptr_sub = .{ .ptr = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    try std.testing.expect(result_gid != ptr_gid);
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(region_gid, result_ref.pointer.info.to);
}

test "ptr_add on non-region pointer errors" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_gid } } });
    results[0].refinement = ptr_gid;

    const result = Inst.apply(state, 1, .{ .ptr_add = .{ .ptr = .{ .inst = 0 } } });
    try std.testing.expectError(error.PtrArithmeticOnNonRegion, result);
}

test "ptr_sub on non-region pointer errors" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const scalar_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = scalar_gid } } });
    results[0].refinement = ptr_gid;

    const result = Inst.apply(state, 1, .{ .ptr_sub = .{ .ptr = .{ .inst = 0 } } });
    try std.testing.expectError(error.PtrArithmeticOnNonRegion, result);
}

test "array_to_slice returns fresh pointer to same region" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const elem_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_gid = makeRegion(&refinements, elem_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = ptr_gid;

    try Inst.apply(state, 1, .{ .array_to_slice = .{ .source = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    try std.testing.expect(result_gid != ptr_gid);
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(region_gid, result_ref.pointer.info.to);
}

test "array_elem_val on region-multiplicity pointer value returns single pointer element" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const pointee_gid = try refinements.appendEntity(.{ .scalar = .{} });
    const region_pointer_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{
        .to = pointee_gid,
        .multiplicity = .region,
    } } });
    results[0].refinement = region_pointer_gid;

    try Inst.apply(state, 1, .{ .array_elem_val = .{ .base = .{ .inst = 0 } } });

    const result_gid = results[1].refinement.?;
    try std.testing.expect(result_gid != region_pointer_gid);
    const result_ref = refinements.at(result_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(.single, result_ref.getMultiplicity());
    try std.testing.expectEqual(pointee_gid, result_ref.pointer.info.to);
}

test "bitcast from [*]T to *T preserves region structure" {
    // When bitcasting from multi-item pointer ([*]T) to single-item pointer (*T),
    // the refinement should still point to the same region. Bitcast changes the
    // type view, not the underlying memory structure.
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // Create source: pointer → region → struct (simulating [*]Header)
    const struct_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = &.{}, .type_id = 123 } });
    const region_gid = makeRegion(&refinements, struct_gid);
    const ptr_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = region_gid } } });
    results[0].refinement = ptr_gid;

    // Dest type: pointer → struct (single-item pointer, no region wrapper)
    const struct_type = Type{ .@"struct" = &.{ .type_id = 123, .fields = &.{} } };
    const ptr_type = Type{ .pointer = .{ .to = &struct_type } };

    // Bitcast from [*]Header to *Header
    try Inst.apply(state, 1, .{ .bitcast = .{ .src = .{ .inst = 0 }, .ty = ptr_type } });

    // Result is a fresh pointer value that preserves the existing region structure.
    try std.testing.expect(results[1].refinement.? != ptr_gid);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
    try std.testing.expectEqual(region_gid, refinements.at(results[1].refinement.?).pointer.info.to);
}

test "a region slot with several targets is still a region" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const target_analyte: Analyte = .{
        .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
        .undefined_safety = .{ .defined = {} },
    };
    const first = try refinements.appendEntity(.{ .scalar = .{ .analyte = target_analyte } });
    const second = try refinements.appendEntity(.{ .scalar = .{ .analyte = target_analyte } });
    const slot = try refinements.appendEntity(.{ .pointer = .{ .analyte = target_analyte, .info = .{ .to = first, .multiplicity = .region } } });
    const value = try refinements.appendEntity(.{ .pointer = .{ .analyte = target_analyte, .info = .{ .to = second } } });

    try addTargets(&refinements, slot, value);

    try std.testing.expectEqual(@as(usize, 2), refinements.at(slot).pointer_union.members.len);
    try std.testing.expectEqual(core.Multiplicity.region, refinements.at(slot).getMultiplicity());
    refinements.at(slot).setMultiplicity(.single);
    try std.testing.expectEqual(core.Multiplicity.single, refinements.at(slot).getMultiplicity());
}

test "a region slot is still a region after a pointer with several targets is stored to it" {
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();
    const first = try refinements.appendEntity(.{ .scalar = .{} });
    const second = try refinements.appendEntity(.{ .scalar = .{} });
    const slot = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = first, .multiplicity = .region } } });
    const value = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try std.testing.allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = first }, .{ .to = second } }),
    } });

    retargetPointerSlot(&refinements, slot, value);

    try std.testing.expectEqual(@as(usize, 2), refinements.at(slot).pointer_union.members.len);
    try std.testing.expectEqual(core.Multiplicity.region, refinements.at(slot).getMultiplicity());
}

const TestArray = struct {
    array_gid: Gid,
    pointer_gid: Gid,
    target_gids: [2]Gid,

    /// A pointer to an array of two pointers with different targets
    fn init(ctx: *Context, refinements: *Refinements) !TestArray {
        const analyte: Analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
            .undefined_safety = .{ .defined = {} },
        };
        const container_analyte: Analyte = .{ .memory_safety = analyte.memory_safety };
        var target_gids: [2]Gid = undefined;
        const fields = try refinements.list.allocator.alloc(Gid, 2);
        for (&target_gids, fields) |*target_gid, *field_gid| {
            target_gid.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = analyte } });
            field_gid.* = try refinements.appendEntity(.{ .pointer = .{ .analyte = analyte, .info = .{ .to = target_gid.* } } });
        }
        const array_gid = try refinements.appendEntity(.{ .@"struct" = .{
            .analyte = container_analyte,
            .fields = fields,
            .type_id = 0,
            .is_array = true,
            .multiplicity = .region,
        } });
        const pointer_gid = try refinements.appendEntity(.{ .pointer = .{ .analyte = analyte, .info = .{ .to = array_gid } } });
        return .{ .array_gid = array_gid, .pointer_gid = pointer_gid, .target_gids = target_gids };
    }
};

test "a constant index selects one element of a tracked array" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const test_array = try TestArray.init(&ctx, &refinements);
    results[0].refinement = test_array.pointer_gid;

    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 0 }, .index = .{ .constant = 1 } } });
    try Inst.apply(state, 2, .{ .ptr_elem_val = .{ .base = .{ .inst = 0 }, .index = .{ .constant = 0 } } });
    try Inst.apply(state, 3, .{ .ptr_elem_val = .{ .base = .{ .inst = 0 } } });

    const fields = refinements.at(test_array.array_gid).@"struct".fields;
    try std.testing.expectEqual(fields[1], refinements.at(results[1].refinement.?).pointer.info.to);
    try std.testing.expectEqual(test_array.target_gids[0], refinements.at(results[2].refinement.?).pointer.info.to);
    // A value from an unknown index can be any of them, and the array stays as it is
    try std.testing.expectEqual(@as(usize, 2), refinements.at(results[3].refinement.?).pointer_union.members.len);
    try std.testing.expect(refinements.at(test_array.array_gid).@"struct".hasSeparateElements());
    refinements.testValid(state.base_gid);
}

test "only a nonzero offset makes the elements of a tracked array one entity" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const test_array = try TestArray.init(&ctx, &refinements);
    results[0].refinement = test_array.pointer_gid;

    try Inst.apply(state, 1, .{ .ptr_add = .{ .ptr = .{ .inst = 0 }, .offset_is_zero = true } });
    try std.testing.expect(refinements.at(test_array.array_gid).@"struct".hasSeparateElements());

    try Inst.apply(state, 2, .{ .ptr_add = .{ .ptr = .{ .inst = 0 } } });
    const array = refinements.at(test_array.array_gid).@"struct";
    try std.testing.expect(!array.hasSeparateElements());
    const members = refinements.at(array.fields[0]).pointer_union.members;
    try std.testing.expectEqual(@as(usize, 2), members.len);
    try std.testing.expectEqual(test_array.target_gids[0], members[0].to);
    try std.testing.expectEqual(test_array.target_gids[1], members[1].to);
    refinements.testValid(state.base_gid);
}

test "ptr_elem_ptr on a pointer union keeps every candidate region" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const region_analyte: Analyte = .{
        .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
        .undefined_safety = .{ .defined = {} },
    };
    const first = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = region_analyte } });
    const second = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = region_analyte } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = region_analyte,
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = first }, .{ .to = second } }),
    } });

    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 0 } } });

    const result_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.pointer_union, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(@as(usize, 2), result_ref.pointer_union.members.len);
    try std.testing.expectEqual(first, result_ref.pointer_union.members[0].to);
    try std.testing.expectEqual(second, result_ref.pointer_union.members[1].to);
    refinements.testValid(state.base_gid);
}

test "cond_br merge ignores the payload of a known-null optional branch" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const new_target = try refinements.appendEntity(.{ .scalar = .{} });
    const payload_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const optional_gid = try refinements.appendEntity(.{ .optional = .{ .to = payload_gid, .analyte = .{ .null_safety = .{ .unknown = {} } } } });

    var some_refinements = try refinements.clone(allocator);
    defer some_refinements.deinit();
    var null_refinements = try refinements.clone(allocator);
    defer null_refinements.deinit();
    some_refinements.at(optional_gid).optional.analyte.null_safety = .{ .non_null = ctx.meta };
    some_refinements.at(payload_gid).pointer.info.to = new_target;
    null_refinements.at(optional_gid).optional.analyte.null_safety = .{ .null = ctx.meta };

    var results = [_]Inst{.{ .refinement = optional_gid }};
    var some_results = results;
    var null_results = results;
    const branches = [_]State{
        testState(&ctx, &some_results, &some_refinements),
        testState(&ctx, &null_results, &null_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);

    // A null optional holds no pointer, so there is only one candidate.
    const payload = refinements.at(refinements.at(optional_gid).optional.to);
    try std.testing.expectEqual(.pointer, std.meta.activeTag(payload.*));
    try std.testing.expectEqual(new_target, payload.pointer.info.to);
}

test "store keeps every target when a pointer slot receives or drops a pointer union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [6]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // inst 0: slot holding a pointer; inst 1 and 2: two candidate targets
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } } } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 2, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    const slot_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    const first = refinements.at(results[1].refinement.?).pointer;
    const second = refinements.at(results[2].refinement.?).pointer;
    results[3].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = try first.analyte.copy(allocator),
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ first.info, second.info }),
    } });

    try Inst.apply(state, 4, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 3 } } });
    const stored_union = refinements.at(slot_gid).pointer_union;
    try std.testing.expectEqual(slot_gid, stored_union.gid);
    try std.testing.expectEqual(@as(usize, 2), stored_union.members.len);
    try std.testing.expectEqual(first.info.to, stored_union.members[0].to);
    try std.testing.expectEqual(second.info.to, stored_union.members[1].to);

    // Overwriting the union with a single pointer leaves only that target.
    try Inst.apply(state, 5, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 2 } } });
    try std.testing.expectEqual(second.info.to, refinements.at(slot_gid).pointer.info.to);
}

fn expectUnionTargets(refinements: *Refinements, gid: Gid, expected: []const Gid) !void {
    const members = refinements.at(gid).pointer_union.members;
    try std.testing.expectEqual(expected.len, members.len);
    for (expected) |target| {
        const found = for (members) |member| {
            if (member.to == target) break true;
        } else false;
        try std.testing.expect(found);
    }
}

test "cond_br merge keeps the pointer from one branch beside the union from the other" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [4]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = targets[3] } } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    retargetPointerSlot(&a_refinements, slot_gid, try a_refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } }));
    b_refinements.at(slot_gid).pointer.info.to = targets[2];

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try expectUnionTargets(&refinements, slot_gid, targets[0..3]);
}

test "cond_br merge drops the target of a pointer that nothing was assigned to" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [2]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .interned = ctx.meta } } } });
    const unassigned = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .placeholder = {} } } } });
    // The result of a block, which one branch leaves without a value
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = unassigned } } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    retargetPointerSlot(&a_refinements, slot_gid, try a_refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } }));

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try expectUnionTargets(&refinements, slot_gid, &targets);
}

test "cond_br merge applies a branch assignment to a slot that already held a union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [4]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    retargetPointerSlot(&a_refinements, slot_gid, try a_refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = targets[2] } } }));

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try expectUnionTargets(&refinements, slot_gid, targets[0..3]);
}

test "cond_br merge collapses a union when every branch assigns the same pointer" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [4]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    for ([_]*Refinements{ &a_refinements, &b_refinements }) |branch| {
        retargetPointerSlot(branch, slot_gid, try branch.appendEntity(.{ .pointer = .{ .info = .{ .to = targets[2] } } }));
    }

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try std.testing.expectEqual(targets[2], refinements.at(slot_gid).pointer.info.to);
}

test "cond_br merge carries state changes made through an unchanged union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [4]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    a_refinements.at(targets[0]).scalar.analyte.undefined_safety = .{ .undefined = .{ .meta = ctx.meta } };

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);
    try expectUnionTargets(&refinements, slot_gid, targets[0..2]);
    try std.testing.expect(refinements.at(targets[0]).scalar.analyte.undefined_safety.? == .inconsistent);
    try std.testing.expect(refinements.at(targets[1]).scalar.analyte.undefined_safety.? == .defined);
}

test "ptr_slice_ptr_ptr on a union slice field updates the original field" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [5]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const region_ty: Type = .{ .scalar = .{ .multiplicity = .region } };
    const slice_ty: Type = .{ .pointer = .{ .to = &region_ty } };

    // inst 0: the slice field; inst 1 and 2: regions; the field may hold either
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = slice_ty } });
    try Inst.apply(state, 1, .{ .alloc = .{ .ty = region_ty } });
    try Inst.apply(state, 2, .{ .alloc = .{ .ty = region_ty } });
    const field_gid = refinements.at(results[0].refinement.?).pointer.info.to;
    const first = refinements.at(results[1].refinement.?).pointer;
    const second = refinements.at(results[2].refinement.?).pointer;
    retargetPointerSlot(&refinements, field_gid, try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = try first.analyte.copy(allocator),
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ first.info, second.info }),
    } }));

    try Inst.apply(state, 3, .{ .ptr_slice_ptr_ptr = .{ .src = .{ .inst = 0 }, .ty = .{ .pointer = .{ .to = &slice_ty } } } });
    try std.testing.expectEqual(field_gid, refinements.at(results[3].refinement.?).pointer.info.to);

    // Assigning slice.ptr must be visible through the field itself.
    try Inst.apply(state, 4, .{ .store = .{ .ptr = .{ .inst = 3 }, .src = .{ .inst = 2 } } });
    try std.testing.expectEqual(second.info.to, refinements.at(field_gid).pointer.info.to);
}

test "array_to_slice on a pointer union keeps every candidate region" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const region_analyte: Analyte = .{
        .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
        .undefined_safety = .{ .defined = {} },
    };
    const first = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = region_analyte } });
    const second = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = region_analyte } });
    results[0].refinement = try refinements.appendEntity(.{ .pointer_union = .{
        .analyte = region_analyte,
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = first }, .{ .to = second } }),
    } });

    try Inst.apply(state, 1, .{ .array_to_slice = .{ .source = .{ .inst = 0 } } });

    const result_ref = refinements.at(results[1].refinement.?);
    try std.testing.expectEqual(.pointer_union, std.meta.activeTag(result_ref.*));
    try std.testing.expectEqual(@as(usize, 2), result_ref.pointer_union.members.len);
    try std.testing.expectEqual(first, result_ref.pointer_union.members[0].to);
    try std.testing.expectEqual(second, result_ref.pointer_union.members[1].to);
    refinements.testValid(state.base_gid);
}

test "early_return merge applies an assignment to a slot that already held a union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var targets: [4]Gid = undefined;
    for (&targets) |*target| target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } } } });
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = targets[0] }, .{ .to = targets[1] } }),
    } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    retargetPointerSlot(&a_refinements, slot_gid, try a_refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = targets[2] } } }));

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.early_return, &results, &ctx, &refinements, &branches, null, null, null);
    try expectUnionTargets(&refinements, slot_gid, targets[0..3]);
}

test "pointers to an entity that a branch made lead to one entity after the merge" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const first_slot = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const second_slot = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });

    var a_refinements = try refinements.clone(allocator);
    defer a_refinements.deinit();
    var b_refinements = try refinements.clone(allocator);
    defer b_refinements.deinit();
    const new_target = try a_refinements.appendEntity(.{ .scalar = .{} });
    a_refinements.at(first_slot).pointer.info.to = new_target;
    a_refinements.at(second_slot).pointer.info.to = new_target;

    var results = [_]Inst{ .{ .refinement = first_slot }, .{ .refinement = second_slot } };
    var a_results = results;
    var b_results = results;
    const branches = [_]State{
        testState(&ctx, &a_results, &a_refinements),
        testState(&ctx, &b_results, &b_refinements),
    };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, null, null);

    const first = pointerCandidates(&refinements, first_slot);
    const second = pointerCandidates(&refinements, second_slot);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    for (first, second) |a, b| try std.testing.expectEqual(a.to, b.to);
}

test "early_return merge keeps allocations from every path when one holds a union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } };

    // Early path: the slot may hold an allocation or an error-path placeholder.
    var early = try refinements.clone(allocator);
    defer early.deinit();
    const early_target = try early.appendEntity(heap);
    const placeholder = try early.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .placeholder = {} } } } });
    retargetPointerSlot(&early, slot_gid, try early.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = early_target }, .{ .to = placeholder } }),
    } }));

    // Main path: the early target's GID belongs to an unrelated entity.
    const unrelated = try refinements.appendEntity(.{ .scalar = .{} });
    try std.testing.expectEqual(early_target, unrelated);
    const main_target = try refinements.appendEntity(heap);
    refinements.at(slot_gid).pointer.info.to = main_target;
    var main = try refinements.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    for (candidates) |candidate| {
        try std.testing.expect(refinements.at(candidate.to).scalar.analyte.memory_safety.? == .allocated);
    }
}

test "a single returning path keeps an allocation shared by a slot and the result" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const old_result = try refinements.appendEntity(.{ .scalar = .{} });
    const return_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_result } } });
    const base_gid: Gid = @intCast(refinements.list.items.len);

    // The caller is in the second run of a loop, and the path returned from a loop of its own
    try refinements.counted_runs.append(allocator, .{ .loop = 7, .run = 1 });
    var early = try refinements.clone(allocator);
    defer early.deinit();
    try early.counted_runs.append(allocator, .{ .loop = 3, .run = 0 });
    const target = try early.appendEntity(.{ .scalar = .{} });
    early.at(slot_gid).pointer.info.to = target;
    early.at(return_gid).pointer.info.to = target;

    // The rest of the function doesn't return, e.g. it panics. Its locals are only in the other table.
    _ = try refinements.appendEntity(.{ .scalar = .{} });
    const local = try refinements.appendEntity(.{ .scalar = .{} });
    var results = [_]Inst{ .{ .refinement = slot_gid, .inst_tag = .{ .arg = .{ .value = slot_gid, .name_id = 0 } } }, .{ .refinement = local } };
    var early_state = testState(&ctx, &results, &early);
    early_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{early_state}, base_gid);

    const slot_target = refinements.at(slot_gid).pointer.info.to;
    try std.testing.expect(slot_target != old_target);
    try std.testing.expectEqual(slot_target, refinements.at(return_gid).pointer.info.to);
    try std.testing.expectEqual(@as(usize, 1), refinements.counted_runs.items.len);
    try std.testing.expectEqual(@as(usize, 7), refinements.counted_runs.items[0].loop);
    try std.testing.expectEqual(slot_gid, results[0].refinement.?);
    try std.testing.expectEqual(null, results[1].refinement);
}

test "early_return merge drops a target another path already freed" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } };
    const old_a = try refinements.appendEntity(heap);
    const old_b = try refinements.appendEntity(heap);
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = old_a }, .{ .to = old_b } }),
    } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);

    // Early path: there was enough room, so nothing changed.
    var early = try refinements.clone(allocator);
    defer early.deinit();

    // Main path (list growth): free the old buffer and point the slot at a new one.
    for ([_]Gid{ old_a, old_b }) |old| {
        refinements.at(old).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    }
    const grown = try refinements.appendEntity(heap);
    retargetPointerSlot(&refinements, slot_gid, try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = grown } } }));
    var main = try refinements.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 1), candidates.len);
    try std.testing.expect(refinements.at(candidates[0].to).scalar.analyte.memory_safety.?.allocated.freed == null);
}

test "early_return merge drops freed targets when the slot holds a union" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } };
    const old_a = try refinements.appendEntity(heap);
    const old_b = try refinements.appendEntity(heap);
    const slot_gid = try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = old_a }, .{ .to = old_b } }),
    } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);

    // Early path: there was enough room, so nothing changed.
    var early = try refinements.clone(allocator);
    defer early.deinit();

    // Main path (list growth): free the old buffer and point the slot at a new one.
    for ([_]Gid{ old_a, old_b }) |old| {
        refinements.at(old).scalar.analyte.memory_safety.?.allocated.freed = .{ .trace = ctx.captureTrace() };
    }
    const remapped = try refinements.appendEntity(heap);
    const grown = try refinements.appendEntity(heap);
    retargetPointerSlot(&refinements, slot_gid, try refinements.appendEntity(.{ .pointer_union = .{
        .members = try allocator.dupe(Refinement.PointerInfo, &.{ .{ .to = remapped }, .{ .to = grown } }),
    } }));
    var main = try refinements.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    for (candidates) |candidate| {
        try std.testing.expect(refinements.at(candidate.to).scalar.analyte.memory_safety.?.allocated.freed == null);
    }
}

test "early_return merge returns every allocation the paths hand back" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } };

    // Two paths hand back different allocations (remap succeeded, or alloc + copy).
    var early = try refinements.clone(allocator);
    defer early.deinit();
    const early_target = try early.appendEntity(heap);
    early.at(slot_gid).pointer.info.to = early_target;

    // Main path: the early target's GID belongs to an unrelated entity.
    const unrelated = try refinements.appendEntity(.{ .scalar = .{} });
    try std.testing.expectEqual(early_target, unrelated);
    const main_target = try refinements.appendEntity(heap);
    refinements.at(slot_gid).pointer.info.to = main_target;
    var main = try refinements.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    for (candidates) |candidate| {
        try std.testing.expect(refinements.at(candidate.to).scalar.analyte.memory_safety.? == .allocated);
    }
}

test "early_return merge keeps a stack candidate beside an allocation" {
    const allocator = std.testing.allocator;

    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();

    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const alloc_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 1 } });
    const old_target = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old_target } } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = alloc_gid,
        .type_id = 1,
        .root_gid = null,
    } } } } };

    // One path hands back a caller's stack value, the other an allocation.
    var early = try refinements.clone(allocator);
    defer early.deinit();
    const early_target = try early.appendEntity(.{ .scalar = .{ .analyte = .{ .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } } } } });
    early.at(slot_gid).pointer.info.to = early_target;

    // Main path: the early target's GID belongs to an unrelated entity.
    const unrelated = try refinements.appendEntity(.{ .scalar = .{} });
    try std.testing.expectEqual(early_target, unrelated);
    const main_target = try refinements.appendEntity(heap);
    refinements.at(slot_gid).pointer.info.to = main_target;
    var main = try refinements.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    try std.testing.expect(refinements.at(candidates[0].to).scalar.analyte.memory_safety.? == .stack);
    try std.testing.expect(refinements.at(candidates[1].to).scalar.analyte.memory_safety.? == .allocated);
}

/// Store a wrapped pointer into a slot of the same type, in a table that starts with
/// `padding` unrelated entities so that it grows at a different step each time.
fn storeWithPadding(comptime wrapper: std.meta.Tag(Refinement), padding: usize) !void {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    for (0..padding) |_| _ = try refinements.appendEntity(.void);

    const Wrapped = struct {
        fn append(table: *Refinements, test_ctx: *Context) ![2]Gid {
            const ms: @import("analysis/memory_safety.zig").MemorySafety = .{ .stack = .{ .trace = test_ctx.captureTrace(), .root_gid = null } };
            const target = try table.appendEntity(.{ .scalar = .{ .analyte = .{ .undefined_safety = .{ .defined = {} }, .memory_safety = ms } } });
            const pointer = try table.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} }, .memory_safety = ms }, .info = .{ .to = target } } });
            const outer = try table.appendEntity(@unionInit(Refinement, @tagName(wrapper), .{ .analyte = .{ .memory_safety = ms }, .to = pointer }));
            return .{ outer, target };
        }
    };
    const slot, _ = try Wrapped.append(&refinements, &ctx);
    const source, const target = try Wrapped.append(&refinements, &ctx);
    const slot_pointer = try refinements.appendEntity(.{ .pointer = .{ .analyte = .{ .undefined_safety = .{ .defined = {} } }, .info = .{ .to = slot } } });

    var results: [3]Inst = @splat(.{});
    results[0].refinement = slot_pointer;
    results[1].refinement = source;
    try Inst.apply(testState(&ctx, &results, &refinements), 2, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .inst = 1 } } });

    const stored = @field(refinements.at(slot).*, @tagName(wrapper)).to;
    try std.testing.expectEqual(target, refinements.at(stored).pointer.info.to);
}

test "storing an optional or error union survives table growth at any point" {
    for (0..80) |padding| {
        try storeWithPadding(.optional, padding);
        try storeWithPadding(.errorunion, padding);
    }
}

test "candidates that differ only in length become one of unknown length" {
    const allocator = std.testing.allocator;
    var members: std.ArrayListUnmanaged(Refinement.PointerInfo) = .empty;
    defer members.deinit(allocator);
    try addCandidate(allocator, &members, .{ .to = 1, .len = 3 });
    try addCandidate(allocator, &members, .{ .to = 1, .len = 3 });
    try addCandidate(allocator, &members, .{ .to = 2, .len = 2 });
    try std.testing.expectEqual(2, members.items.len);
    try std.testing.expectEqual(3, members.items[0].len);
    try addCandidate(allocator, &members, .{ .to = 1, .len = 1 });
    try std.testing.expectEqual(2, members.items.len);
    try std.testing.expectEqual(null, members.items[0].len);
    // Once unknown, it stays unknown
    try addCandidate(allocator, &members, .{ .to = 1, .len = 3 });
    try std.testing.expectEqual(null, members.items[0].len);
    try std.testing.expectEqual(2, members.items[1].len);
}

test "a pointer to the first elements of an array only covers these for a moment" {
    const allocator = std.testing.allocator;
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const first = try refinements.appendEntity(.{ .scalar = .{} });
    const second = try refinements.appendEntity(.{ .scalar = .{} });
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{
        .fields = try allocator.dupe(Gid, &.{ first, second }),
        .is_array = true,
        .multiplicity = .region,
        .type_id = 0,
    } });
    const pointer_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = array_gid, .len = 1 } } });

    const targets = (try narrowTargets(&refinements, pointer_gid)).?;
    const part = refinements.at(refinements.at(pointer_gid).pointer.info.to).@"struct";
    try std.testing.expectEqualSlices(Gid, &.{first}, part.fields);
    restoreTargets(&refinements, pointer_gid, targets);
    try std.testing.expectEqual(array_gid, refinements.at(pointer_gid).pointer.info.to);
    try std.testing.expectEqual(2, refinements.at(array_gid).@"struct".fields.len);

    setLength(&refinements, pointer_gid, 2);
    try std.testing.expectEqual(null, try narrowTargets(&refinements, pointer_gid));
    setLength(&refinements, pointer_gid, null);
    try std.testing.expectEqual(null, try narrowTargets(&refinements, pointer_gid));
}

test "an index into a sampled array is only one element if it has an entity of its own" {
    const array: Refinement.Struct = .{ .fields = &.{ 5, 6, 7 }, .is_array = true, .is_sample = true, .type_id = 0 };
    try std.testing.expectEqual(5, (ElementIndex{ .constant = 0 }).fieldOf(array));
    try std.testing.expectEqual(6, (ElementIndex{ .constant = 1 }).fieldOf(array));
    try std.testing.expectEqual(null, (ElementIndex{ .constant = 2 }).fieldOf(array));
    try std.testing.expectEqual(null, (ElementIndex{ .constant = 9 }).fieldOf(array));
    try std.testing.expectEqual(null, (ElementIndex{ .unknown = {} }).fieldOf(array));
    const rest: ElementIndex = .{ .constant = Refinements.rest_run };
    try std.testing.expectEqual(7, rest.fieldOf(array));

    var short = array;
    short.is_sample = false;
    try std.testing.expectEqual(7, (ElementIndex{ .constant = 2 }).fieldOf(short));
    try std.testing.expectEqual(null, rest.fieldOf(short));
}

test "the last element of a sampled literal can be any of the rest" {
    const allocator = std.testing.allocator;
    var buf: [1024]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    const fields = try allocator.alloc(Gid, 5);
    var targets: [5]Gid = undefined;
    for (fields, &targets) |*field, *target| {
        target.* = try refinements.appendEntity(.{ .scalar = .{ .analyte = .{
            .memory_safety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } },
        } } });
        field.* = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target.* } } });
    }
    const array_gid = try refinements.appendEntity(.{ .@"struct" = .{ .fields = fields, .is_array = true, .multiplicity = .region, .type_id = 0 } });
    splatInit(&refinements, array_gid, &ctx, .defined);
    try sampleElements(&refinements, array_gid);
    const array = refinements.at(array_gid).@"struct";
    try std.testing.expect(array.is_sample);
    try std.testing.expectEqual(Refinements.sample_len, array.fields.len);
    try std.testing.expectEqual(targets[1], refinements.at(array.fields[1]).pointer.info.to);
    const rest = refinements.at(array.fields[2]).pointer_union.members;
    try std.testing.expectEqual(3, rest.len);
    for (rest, targets[2..]) |member, target| try std.testing.expectEqual(target, member.to);
}

test "storing a constant of a recursive type replaces a target without structure" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [2]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    // The type of a constant is one level deeper than that of the memory
    const node_type: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{
        .{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .recursive = 100 } } } } },
    } } };
    const constant_type: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{
        .{ .optional = .{ .to = &.{ .pointer = .{ .to = &node_type } } } },
    } } };

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = node_type } });
    try Inst.apply(state, 1, .{ .store = .{ .ptr = .{ .inst = 0 }, .src = .{ .interned = .{ .ip_idx = 1, .ty = constant_type } } } });

    const node = refinements.at(refinements.at(results[0].refinement.?).pointer.info.to).@"struct";
    const next = refinements.at(refinements.at(node.fields[0]).optional.to).pointer;
    try std.testing.expectEqual(.@"struct", std.meta.activeTag(refinements.at(next.info.to).*));
    refinements.testValid(state.base_gid);
}

test "elements of a global array are found through its address" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const array_type: Type = .{ .array = .{ .len = 2, .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = array_type, .loc = .{}, .children = .{ .scalar = {} } },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    var results: [4]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const address: Src = .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &array_type } } } };

    try Inst.apply(state, 0, .{ .ptr_elem_ptr = .{ .base = address, .index = .{ .constant = 1 } } });
    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{ .base = address } });
    try Inst.apply(state, 2, .{ .array_to_slice = .{ .source = address } });
    try Inst.apply(state, 3, .{ .ptr_add = .{ .ptr = address, .offset_is_zero = true } });

    const array_gid = refinements.at(refinements.getGlobal(1).?).pointer.info.to;
    const fields = refinements.at(array_gid).@"struct".fields;
    try std.testing.expectEqual(fields[1], refinements.at(results[0].refinement.?).pointer.info.to);
    const members = refinements.at(results[1].refinement.?).pointer_union.members;
    try std.testing.expectEqual(@as(usize, 2), members.len);
    try std.testing.expectEqual(fields[0], members[0].to);
    try std.testing.expectEqual(fields[1], members[1].to);
    try std.testing.expectEqual(array_gid, refinements.at(results[2].refinement.?).pointer.info.to);
    try std.testing.expectEqual(array_gid, refinements.at(results[3].refinement.?).pointer.info.to);
    refinements.testValid(0);
}

test "parts of a global refer to the same entities as the global" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const pointer_type: Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const short_type: Type = .{ .array = .{ .len = 4, .to = &pointer_type } };
    const long_type: Type = .{ .array = .{ .len = 3, .is_sample = true, .to = &pointer_type } };
    const struct_type: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ .{ .scalar = .{} }, short_type } } };
    const bytes_type: Type = .{ .scalar = .{ .multiplicity = .region } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .undefined = .{ .to = &short_type } }, .loc = .{} },
        .{ .ip_idx = 2, .ty = long_type, .loc = .{} },
        .{ .ip_idx = 3, .ty = struct_type, .type_id = 100, .loc = .{} },
        .{ .ip_idx = 4, .ty = bytes_type, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();

    refinements.addGlobalPart(1, 11, &.{.{ .element = 2 }});
    refinements.addGlobalPart(1, 12, &.{});
    refinements.addGlobalSlice(1, 13, &.{}, 0, 2, 4);
    refinements.addGlobalPart(2, 21, &.{.{ .element = 1 }});
    refinements.addGlobalPart(2, 22, &.{.{ .element = 10 }});
    refinements.addGlobalSlice(2, 23, &.{}, 0, 20, 20);
    refinements.addGlobalPart(3, 31, &.{ .{ .field = 1 }, .{ .element = 3 } });
    refinements.addGlobalPart(4, 41, &.{.{ .element = 3 }});

    const targetOf = struct {
        fn get(table: *Refinements, ip_idx: u32) Gid {
            return table.at(table.getGlobal(ip_idx).?).pointer.info.to;
        }
    }.get;
    const short = refinements.at(targetOf(&refinements, 1)).@"struct".fields;
    try std.testing.expectEqual(short[2], targetOf(&refinements, 11));
    try std.testing.expectEqual(targetOf(&refinements, 1), targetOf(&refinements, 12));
    try std.testing.expectEqual(targetOf(&refinements, 1), targetOf(&refinements, 13));
    try std.testing.expectEqual(@as(?usize, 2), refinements.at(refinements.getGlobal(13).?).pointer.info.len);
    // Reaching an element leaves its state alone
    try std.testing.expect(refinements.at(short[2]).pointer.analyte.undefined_safety.? == .undefined);

    const long = refinements.at(targetOf(&refinements, 2)).@"struct".fields;
    try std.testing.expectEqual(long[1], targetOf(&refinements, 21));
    // An element without a field of its own can be any of them
    try std.testing.expectEqual(@as(usize, 3), refinements.at(refinements.getGlobal(22).?).pointer_union.members.len);
    try std.testing.expectEqual(@as(?usize, 3), refinements.at(refinements.getGlobal(23).?).pointer.info.len);

    const inner = refinements.at(refinements.at(targetOf(&refinements, 3)).@"struct".fields[1]).@"struct".fields;
    try std.testing.expectEqual(inner[3], targetOf(&refinements, 31));
    try std.testing.expectEqual(targetOf(&refinements, 4), targetOf(&refinements, 41));
    refinements.testValid(0);
}

test "a slot in a global stays there when a pointer from the stack is stored" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const pointer_type: Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const array_type: Type = .{ .array = .{ .len = 2, .to = &pointer_type } };
    const global_defs = [_]Refinements.GlobalDef{.{ .ip_idx = 1, .ty = array_type, .loc = .{} }};
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    try ctx.push_fn("test");
    defer ctx.pop_fn();

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{
        .base = .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &array_type } } } },
        .index = .{ .constant = 1 },
    } });
    try Inst.apply(state, 2, .{ .store = .{ .ptr = .{ .inst = 1 }, .src = .{ .inst = 0 } } });

    const slot = refinements.at(refinements.at(results[1].refinement.?).pointer.info.to).pointer;
    try std.testing.expect(slot.analyte.memory_safety.? == .interned);
    try std.testing.expectEqual(refinements.at(results[0].refinement.?).pointer.info.to, slot.info.to);
}

test "the address of a field of a global keeps its origin" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const scalar_type: Type = .{ .scalar = .{} };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ scalar_type, scalar_type } } }, .type_id = 100, .loc = .{}, .children = .{ .struct_fields = &.{ null, 11 } } },
        .{ .ip_idx = 2, .ty = .{ .pointer = .{ .to = &scalar_type } }, .loc = .{} },
        .{ .ip_idx = 11, .ty = scalar_type, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();

    refinements.addGlobalPart(1, 11, &.{.{ .field = 1 }}); // was already registered as a field
    refinements.addGlobalPart(1, 12, &.{.{ .field = 0 }});
    refinements.setGlobalTarget(2, 11, false);

    const pointer = refinements.at(refinements.getGlobal(2).?).pointer.info.to;
    for ([_]Gid{ refinements.getGlobal(11).?, refinements.getGlobal(12).?, pointer }, [_]usize{ 1, 0, 1 }) |gid, field_index| {
        const origin = refinements.at(gid).pointer.analyte.fieldparentptr_safety orelse return error.NoOrigin;
        try std.testing.expectEqual(field_index, origin.field_index);
        try std.testing.expectEqual(@as(Refinements.Tid, 100), origin.container_type_id);
    }
    refinements.testValid(0);
}

test "pointers inside of a global are linked to what they start with" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const scalar_type: Type = .{ .scalar = .{} };
    const pointer_type: Type = .{ .pointer = .{ .to = &scalar_type } };
    const optional_type: Type = .{ .optional = .{ .to = &pointer_type } };
    const sample_type: Type = .{ .array = .{ .len = 3, .is_sample = true, .to = &pointer_type } };
    const undefined_scalar: Type = .{ .undefined = .{ .to = &scalar_type } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = undefined_scalar, .loc = .{} },
        .{ .ip_idx = 2, .ty = undefined_scalar, .loc = .{} },
        .{ .ip_idx = 3, .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ scalar_type, optional_type, sample_type, .{ .recursive = 100 } } } }, .type_id = 100, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    refinements.addGlobalPart(1, 11, &.{});
    refinements.addGlobalPart(2, 12, &.{});
    const first = refinements.at(refinements.getGlobal(1).?).pointer.info.to;
    const second = refinements.at(refinements.getGlobal(2).?).pointer.info.to;
    const fields = refinements.at(refinements.at(refinements.getGlobal(3).?).pointer.info.to).@"struct".fields;
    const elements = refinements.at(fields[2]).@"struct".fields;
    const own_target = refinements.at(elements[1]).pointer.info.to;

    refinements.setNestedTargets(3, &.{
        .{ .path = &.{.{ .field = 1 }}, .target = 11 },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 0 } }, .target = 11 },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 1 } }, .target = null },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 1 } }, .target = 12 },
        // These share the entity of the elements without one of their own
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 2 } }, .target = 11 },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 30 } }, .target = 12 },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 31 } }, .target = 12 },
        // The type isn't described that far
        .{ .path = &.{ .{ .field = 3 }, .{ .field = 1 } }, .target = 11 },
    });

    try std.testing.expectEqual(first, refinements.at(refinements.at(fields[1]).optional.to).pointer.info.to);
    try std.testing.expectEqual(first, refinements.at(elements[0]).pointer.info.to);
    // Another target that isn't tracked is still possible
    const with_own = refinements.at(elements[1]).pointer_union.members;
    try std.testing.expectEqual(@as(usize, 2), with_own.len);
    try std.testing.expectEqual(own_target, with_own[0].to);
    try std.testing.expectEqual(second, with_own[1].to);
    const rest = refinements.at(elements[2]).pointer_union;
    try std.testing.expectEqual(@as(usize, 2), rest.members.len);
    try std.testing.expectEqual(first, rest.members[0].to);
    try std.testing.expectEqual(second, rest.members[1].to);
    try std.testing.expect(rest.analyte.undefined_safety.? == .defined);
    try std.testing.expect(refinements.at(first).scalar.analyte.undefined_safety.? == .undefined);
    refinements.testValid(0);
}

test "optionals inside of a global are as null as they start" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const scalar_type: Type = .{ .scalar = .{} };
    const optional_type: Type = .{ .optional = .{ .to = &scalar_type } };
    const sample_type: Type = .{ .array = .{ .len = 3, .is_sample = true, .to = &optional_type } };
    const error_type: Type = .{ .errorunion = .{ .to = &optional_type } };
    const nested_type: Type = .{ .optional = .{ .to = &error_type } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ optional_type, optional_type, sample_type, error_type, .{ .recursive = 100 }, optional_type, nested_type, optional_type } } }, .type_id = 100, .loc = .{} },
        // The optional in it needs a state as well
        .{ .ip_idx = 2, .ty = nested_type, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    const fields = refinements.at(refinements.at(refinements.getGlobal(1).?).pointer.info.to).@"struct".fields;
    const elements = refinements.at(fields[2]).@"struct".fields;

    refinements.setNestedOptionals(1, .{ .file = "test.zig", .line = 7, .column = 1 }, &.{
        .{ .path = &.{.{ .field = 0 }}, .is_null = true },
        .{ .path = &.{.{ .field = 1 }}, .is_null = false },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 0 } }, .is_null = true },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 1 } }, .is_null = false },
        // These share the entity of the elements without one of their own
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 2 } }, .is_null = true },
        .{ .path = &.{ .{ .field = 2 }, .{ .element = 30 } }, .is_null = false },
        .{ .path = &.{.{ .field = 3 }}, .is_null = true },
        // An optional in another one
        .{ .path = &.{.{ .field = 6 }}, .is_null = false },
        .{ .path = &.{.{ .field = 6 }}, .depth = 1, .is_null = true },
        // The type isn't described that far
        .{ .path = &.{ .{ .field = 4 }, .{ .field = 0 } }, .is_null = true },
        // All elements of this array are the entity itself
        .{ .path = &.{ .{ .field = 7 }, .{ .element = 1 } }, .is_null = true },
    });

    const payload = refinements.at(fields[3]).errorunion.to;
    const inner = refinements.at(refinements.at(fields[6]).optional.to).errorunion.to;
    const NullState = std.meta.Tag(@import("analysis/null_safety.zig").NullSafety);
    for (
        [_]Gid{ fields[0], fields[1], elements[0], elements[1], elements[2], payload, fields[5], fields[6], inner, fields[7] },
        // A loop over a list has to know that it runs, so having a value is proven
        [_]NullState{ .null, .proven_non_null, .null, .proven_non_null, .unknown, .null, .unknown, .proven_non_null, .null, .unknown },
    ) |gid, expected| {
        try std.testing.expectEqual(expected, std.meta.activeTag(refinements.at(gid).optional.analyte.null_safety.?));
    }
    // Where an error says that it was set to null
    try std.testing.expectEqual(@as(u32, 7), refinements.at(fields[0]).optional.analyte.null_safety.?.null.line);
    refinements.testValid(0);
}

test "copying keeps the placeholder for a recursive type" {
    const allocator = std.testing.allocator;
    var src = Refinements.init(allocator);
    defer src.deinit();
    // It is the first entity, so its missing target would be itself
    const placeholder_gid = try src.appendEntity(.{ .recursive = .{ .to = 0 } });
    const pointer_gid = try src.appendEntity(.{ .pointer = .{ .info = .{ .to = placeholder_gid } } });
    var dst = Refinements.init(allocator);
    defer dst.deinit();
    _ = try dst.appendEntity(.{ .recursive = .{ .to = 0 } });

    const copied_gid = try src.at(pointer_gid).*.copyTo(&src, &dst);
    const copied_target = dst.at(copied_gid).pointer.info.to;
    try std.testing.expectEqual(@as(Gid, 0), dst.at(copied_target).recursive.to);
    // Replace an existing value
    try dst.at(copied_gid).clobber_structured(&dst, src.at(pointer_gid).*, &src);
    try std.testing.expectEqual(@as(Gid, 0), dst.at(dst.at(copied_gid).pointer.info.to).recursive.to);
}

test "a global can start with a value of a recursive type" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const global_defs = [_]Refinements.GlobalDef{
        // The placeholder for the recursion is the first entity, which is also what it refers to
        .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &.{ .recursive = 100 } } }, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    const value = refinements.at(refinements.getGlobal(1).?).pointer.info.to;
    try std.testing.expect(refinements.at(value).pointer.analyte.undefined_safety.? == .defined);
}

test "a global pointer is linked to what it starts with" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const pointer_type: Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };
    const short_type: Type = .{ .array = .{ .len = 2, .to = &pointer_type } };
    const long_type: Type = .{ .array = .{ .len = 3, .is_sample = true, .to = &pointer_type } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .undefined = .{ .to = &short_type } }, .loc = .{} },
        .{ .ip_idx = 2, .ty = long_type, .loc = .{} },
        .{ .ip_idx = 3, .ty = .{ .pointer = .{ .to = &pointer_type } }, .loc = .{} },
        .{ .ip_idx = 4, .ty = .{ .pointer = .{ .to = &short_type } }, .loc = .{} },
        .{ .ip_idx = 5, .ty = .{ .pointer = .{ .to = &pointer_type } }, .loc = .{} },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    refinements.addGlobalPart(1, 11, &.{.{ .element = 1 }});
    refinements.addGlobalSlice(1, 12, &.{}, 0, 2, 2);
    refinements.addGlobalPart(2, 21, &.{.{ .element = 10 }});
    const valueOf = struct {
        fn get(table: *Refinements, ip_idx: u32) Refinements.Refinement {
            return table.at(table.at(table.getGlobal(ip_idx).?).pointer.info.to).*;
        }
    }.get;

    refinements.setGlobalTarget(3, 11, false);
    try std.testing.expectEqual(valueOf(&refinements, 1).@"struct".fields[1], valueOf(&refinements, 3).pointer.info.to);
    refinements.setGlobalTarget(4, 12, true);
    refinements.setGlobalTarget(5, 21, false);

    const array = valueOf(&refinements, 1).@"struct";
    try std.testing.expect(!array.hasSeparateElements()); // the slice at 4 asked for that
    try std.testing.expectEqual(array.fields[0], valueOf(&refinements, 3).pointer.info.to);
    try std.testing.expectEqual(@as(?usize, 2), valueOf(&refinements, 4).pointer.info.len);
    // Linking leaves the target's state alone, and the pointer itself has a value
    try std.testing.expect(refinements.at(array.fields[0]).pointer.analyte.undefined_safety.? == .undefined);
    try std.testing.expect(valueOf(&refinements, 3).pointer.analyte.undefined_safety.? == .defined);
    // It can start with any of several elements
    const candidates = valueOf(&refinements, 5).pointer_union;
    try std.testing.expectEqual(@as(usize, 3), candidates.members.len);
    try std.testing.expectEqual(refinements.at(refinements.getGlobal(5).?).pointer.info.to, candidates.gid);
    try std.testing.expect(candidates.analyte.undefined_safety.? == .defined);
    refinements.testValid(0);
}

test "using a slice that starts later in a global array merges its elements" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const array_type: Type = .{ .array = .{ .len = 4, .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } };
    const global_defs = [_]Refinements.GlobalDef{.{ .ip_idx = 1, .ty = array_type, .loc = .{} }};
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try std.testing.expect(Inst.globalsFitLoop(state, &.{}, &.{1}, false));
    refinements.addGlobalPart(1, 2, &.{.{ .element = 3 }});
    refinements.addGlobalSlice(1, 3, &.{}, 1, 2, 4);
    const array_gid = refinements.at(refinements.getGlobal(1).?).pointer.info.to;
    try std.testing.expect(refinements.at(array_gid).@"struct".hasSeparateElements());

    Inst.mergeGlobalElements(state, 3); // before it is used

    const array = refinements.at(array_gid).@"struct";
    try std.testing.expect(!array.hasSeparateElements());
    try std.testing.expectEqual(array.fields[0], refinements.at(refinements.getGlobal(2).?).pointer.info.to);
    // A loop can't run once per element anymore
    try std.testing.expect(!Inst.globalsFitLoop(state, &.{}, &.{1}, false));
    refinements.testValid(0);
}

test "elements of a constant table are constants" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [7]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const array_type: Type = .{ .array = .{ .len = 2, .to = &.{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } } } };
    const value: Src = .{ .interned = .{ .ip_idx = 1, .ty = array_type } };
    const address: Src = .{ .interned = .{ .ip_idx = 2, .ty = .{ .pointer = .{ .to = &array_type } } } };

    try Inst.apply(state, 0, .{ .array_elem_val = .{ .base = value } });
    try Inst.apply(state, 1, .{ .ptr_elem_val = .{ .base = address } });
    try Inst.apply(state, 2, .{ .ptr_elem_ptr = .{ .base = address, .index = .{ .constant = 1 } } });
    try Inst.apply(state, 3, .{ .ptr_elem_ptr = .{ .base = address } });
    try Inst.apply(state, 4, .{ .load = .{ .ptr = .{ .inst = 3 } } });
    try Inst.apply(state, 5, .{ .ptr_add = .{ .ptr = address } });
    try Inst.apply(state, 6, .{ .array_to_slice = .{ .source = address } });

    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(results[0].refinement.?).*));
    try std.testing.expectEqual(.pointer, std.meta.activeTag(refinements.at(results[1].refinement.?).*));
    try std.testing.expectEqual(@as(usize, 2), refinements.at(results[3].refinement.?).pointer_union.members.len);
    refinements.testValid(state.base_gid);
}

test "an undefined global array still has elements" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const array_type: Type = .{ .array = .{ .len = 2, .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .undefined = .{ .to = &array_type } }, .loc = .{}, .children = .{ .scalar = {} } },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();
    var results: [1]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    try Inst.apply(state, 0, .{ .ptr_elem_ptr = .{
        .base = .{ .interned = .{ .ip_idx = 1, .ty = .{ .pointer = .{ .to = &array_type } } } },
        .index = .{ .constant = 0 },
    } });

    const array = refinements.at(refinements.at(refinements.getGlobal(1).?).pointer.info.to).@"struct";
    try std.testing.expectEqual(array.fields[0], refinements.at(results[0].refinement.?).pointer.info.to);
    refinements.testValid(0);
}

test "optional_payload_ptr_set points to the payload and makes the optional non-null" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [3]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const pair: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } } } };
    try Inst.apply(state, 0, .{ .ret_ptr = .{ .ty = .{ .optional = .{ .to = &pair } } } });
    try Inst.apply(state, 1, .{ .optional_payload_ptr_set = .{ .src = .{ .inst = 0 } } });
    try Inst.apply(state, 2, .{ .struct_field_ptr = .{ .base = .{ .inst = 1 }, .field_index = 1, .ty = .{ .pointer = .{ .to = &.{ .scalar = .{} } } } } });

    const optional = refinements.at(refinements.at(results[0].refinement.?).pointer.info.to).optional;
    try std.testing.expectEqual(optional.to, refinements.at(results[1].refinement.?).pointer.info.to);
    try std.testing.expect(splatPayloadPresent(&refinements, refinements.at(results[0].refinement.?).pointer.info.to));
    try std.testing.expectEqual(refinements.at(optional.to).@"struct".fields[1], refinements.at(results[2].refinement.?).pointer.info.to);
    refinements.testValid(0);
}

test "optionals inside a global have a null state" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    const optional_type: Type = .{ .optional = .{ .to = &.{ .pointer = .{ .to = &.{ .scalar = .{} } } } } };
    const global_defs = [_]Refinements.GlobalDef{
        .{ .ip_idx = 1, .ty = .{ .array = .{ .len = 2, .to = &optional_type } }, .loc = .{}, .children = .{ .scalar = {} } },
        .{ .ip_idx = 2, .ty = .{ .null = .{ .to = optional_type.optional.to } }, .loc = .{}, .children = .{ .null = {} } },
    };
    var refinements = Refinements.initWithGlobals(allocator, &ctx, &global_defs);
    defer refinements.deinit();

    refinements.testValid(0);
}

test "a pointer to one of several array elements reaches the parts of each" {
    const allocator = std.testing.allocator;
    var buf: [4096]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();
    var results: [8]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);
    const slice_type: Type = .{ .pointer = .{ .to = &.{ .scalar = .{ .multiplicity = .region } } } };
    const slices: Type = .{ .array = .{ .len = 2, .to = &slice_type } };
    const optionals: Type = .{ .array = .{ .len = 2, .to = &.{ .optional = .{ .to = &slice_type } } } };
    const scalar_pointer: Type = .{ .pointer = .{ .to = &.{ .scalar = .{} } } };

    try Inst.apply(state, 0, .{ .alloc = .{ .ty = slices } });
    try Inst.apply(state, 1, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 0 } } });
    try Inst.apply(state, 2, .{ .ptr_slice_len_ptr = .{ .src = .{ .inst = 1 }, .ty = scalar_pointer } });
    try Inst.apply(state, 3, .{ .ptr_slice_ptr_ptr = .{ .src = .{ .inst = 1 }, .ty = .{ .pointer = .{ .to = &slice_type } } } });
    try Inst.apply(state, 4, .{ .alloc = .{ .ty = optionals } });
    try Inst.apply(state, 5, .{ .ptr_elem_ptr = .{ .base = .{ .inst = 4 } } });
    try Inst.apply(state, 6, .{ .optional_payload_ptr = .{ .src = .{ .inst = 5 } } });

    try std.testing.expectEqual(.scalar, std.meta.activeTag(refinements.at(refinements.at(results[2].refinement.?).pointer.info.to).*));
    const slice_fields = refinements.at(refinements.at(results[0].refinement.?).pointer.info.to).@"struct".fields;
    const slice_members = refinements.at(results[3].refinement.?).pointer_union.members;
    try std.testing.expectEqual(@as(usize, 2), slice_members.len);
    for (slice_fields, slice_members) |field_gid, member| try std.testing.expectEqual(field_gid, member.to);
    const optional_fields = refinements.at(refinements.at(results[4].refinement.?).pointer.info.to).@"struct".fields;
    const payload_members = refinements.at(results[6].refinement.?).pointer_union.members;
    try std.testing.expectEqual(@as(usize, 2), payload_members.len);
    for (optional_fields, payload_members) |field_gid, member| {
        try std.testing.expectEqual(refinements.at(field_gid).optional.to, member.to);
    }
    refinements.testValid(state.base_gid);
}

test "a struct can be seen as several numbers, but not as several structs" {
    var buf: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(std.testing.allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(std.testing.allocator);
    defer refinements.deinit();
    var results: [5]Inst = @splat(.{});
    const state = testState(&ctx, &results, &refinements);

    const struct_type: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = &.{ .{ .scalar = .{} }, .{ .scalar = .{} } } } };
    const many_structs: Type = .{ .@"struct" = &.{ .type_id = 100, .fields = struct_type.@"struct".fields, .multiplicity = .region } };
    const many_numbers: Type = .{ .scalar = .{ .multiplicity = .region } };
    try Inst.apply(state, 0, .{ .alloc = .{ .ty = struct_type } });
    try Inst.apply(state, 1, .{ .bitcast = .{ .src = .{ .inst = 0 }, .ty = .{ .pointer = .{ .to = &many_numbers } } } });
    try Inst.apply(state, 2, .{ .bitcast = .{ .src = .{ .inst = 0 }, .ty = .{ .pointer = .{ .to = &many_structs } } } });
    try Inst.apply(state, 3, .{ .alloc = .{ .ty = .{ .scalar = .{} } } });
    try Inst.apply(state, 4, .{ .bitcast = .{ .src = .{ .inst = 3 }, .ty = .{ .pointer = .{ .to = &many_numbers } } } });

    for ([_]usize{ 1, 2, 4 }, [_]bool{ true, false, false }) |inst, has_many| {
        try std.testing.expectEqual(has_many, refinements.at(results[inst].refinement.?).hasRegionAccess(&refinements));
    }
}

test "early_return merge keeps that a struct is seen as several numbers" {
    const allocator = std.testing.allocator;
    var buf: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const target = try refinements.appendEntity(.{ .scalar = .{} });
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = target } } });
    const return_gid = try refinements.appendEntity(.void);
    const base_gid: Gid = @intCast(refinements.list.items.len);
    var early = try refinements.clone(allocator);
    defer early.deinit();
    early.at(slot_gid).pointer.info.raw_bytes = .cast;
    var main = try early.clone(allocator);
    defer main.deinit();

    var results = [_]Inst{.{ .refinement = slot_gid }};
    var early_state = testState(&ctx, &results, &early);
    var main_state = testState(&ctx, &results, &main);
    early_state.return_gid = return_gid;
    main_state.return_gid = return_gid;
    try splatMergeEarlyReturns(&results, &ctx, &refinements, &.{ early_state, main_state }, base_gid);
    try std.testing.expectEqual(Refinement.RawBytes.cast, refinements.at(slot_gid).pointer.info.raw_bytes.?);
}

test "pointer merge keeps a target that only one path assigned" {
    const allocator = std.testing.allocator;
    var buf: [256]u8 = undefined;
    var discarding = std.Io.Writer.Discarding.init(&buf);
    var ctx = Context.init(allocator, &discarding.writer);
    defer ctx.deinit();
    var refinements = Refinements.init(allocator);
    defer refinements.deinit();

    const allocator_gid = try refinements.appendEntity(.{ .allocator = .{ .type_id = 7 } });
    const heap: Refinement = .{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .allocated = .{
        .trace = ctx.captureTrace(),
        .allocator_gid = allocator_gid,
        .type_id = 7,
        .root_gid = null,
    } } } } };
    // Like the result of a remap: every path has the entity, but only where it succeeded is it an allocation
    const remapped = try refinements.appendEntity(.{ .scalar = .{ .multiplicity = .region, .analyte = .{ .memory_safety = .{ .placeholder = {} } } } });
    const old = try refinements.appendEntity(heap);
    const slot_gid = try refinements.appendEntity(.{ .pointer = .{ .info = .{ .to = old } } });
    const base_len: Gid = @intCast(refinements.list.items.len);

    var success = try refinements.clone(allocator);
    defer success.deinit();
    success.at(remapped).scalar.analyte = heap.scalar.analyte;
    success.at(slot_gid).pointer.info.to = remapped;
    var failure = try refinements.clone(allocator);
    defer failure.deinit();
    const grown = try failure.appendEntity(heap);
    failure.at(slot_gid).pointer.info.to = grown;

    // The slot is merged before the result of the remap
    var results = [_]Inst{ .{ .refinement = slot_gid }, .{ .refinement = remapped } };
    const branches = [_]State{ testState(&ctx, &results, &success), testState(&ctx, &results, &failure) };
    try splatMerge(.cond_br, &results, &ctx, &refinements, &branches, null, base_len, null);

    const candidates = pointerCandidates(&refinements, slot_gid);
    try std.testing.expectEqual(@as(usize, 2), candidates.len);
    try std.testing.expectEqual(remapped, candidates[0].to);
}
