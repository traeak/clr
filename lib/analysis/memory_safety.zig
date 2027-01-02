const std = @import("std");
const Inst = @import("../Inst.zig");
const Refinements = @import("../Refinements.zig");
const Analyte = @import("../Analyte.zig");
const Gid = Refinements.Gid;
const core = @import("../core.zig");
const Meta = core.Meta;
const tag = @import("../tag.zig");
const gates = @import("gates.zig");
const Context = @import("../Context.zig");
const State = @import("../lib.zig").State;

// =========================================================================
// State types
// =========================================================================

pub const Free = struct {
    trace: Context.Trace,
    name_at_free: ?[]const u8 = null, // Full path name (arena-allocated at store time)
};

pub const Stack = struct {
    trace: Context.Trace,
    root_gid: ?Gid, // null = root, else parent container gid
    name: Name = .{ .other = {} },

    pub const Name = union(enum) {
        variable: u32, // Name ID (resolved via ctx.getName at error time)
        parameter: u32, // Name ID (resolved via ctx.getName at error time)
        other: void,
    };
};

pub const Allocated = struct {
    trace: Context.Trace,
    root_gid: ?Gid, // null = root, else parent container gid
    freed: ?Free = null, // null = still allocated, has value = freed
    /// Where some path freed it, if others didn't. Only matters for pointers with `info.dangling`: the others
    /// got another value on that path, e.g. a larger allocation or null.
    partly_freed: ?Free = null,

    /// The caller of an exported function made it. It can be freed, with an allocator and in a way that CLR
    /// doesn't know, but it isn't a leak if it is kept.
    from_caller: bool = false,

    allocator_gid: Gid, // GID of the allocator used for this allocation (for mismatch detection)
    type_id: u32, // Type ID for error messages (from allocator refinement's type_id)
    name_at_alloc: ?[]const u8 = null, // Full path name when allocated (e.g., "container.ptr")
    // NOTE: Whether this is a slice (alloc) or single-item (create) allocation is determined
    // by WHERE the Allocated metadata lives:
    // - On a region → slice allocation (from alloc)
    // - On an element (scalar/struct) with no region above → single-item (from create)
    // - On an element wrapped in a region (from bitcast) → single-item (region has no .allocated)
};

pub const MemorySafety = union(enum) {
    stack: Stack,
    interned: Meta, // Comptime/interned values (globals, string literals, etc.)
    allocated: Allocated,

    /// only allowed on error unions.
    /// marks errorunions from allocation instructions.
    /// On error path, these are "phantom" allocations that didn't actually happen.
    /// cond_br looks up the errorunion directly via is_non_err.src from inst_tag.
    error_stub: void,

    /// pointer's gid is a placeholder and the pointer's value is actually
    /// still undefined.
    placeholder: void,

    pub fn initModule(allocator: std.mem.Allocator) !void {
        _ = allocator;
    }

    pub fn deinitModule() void {}

    fn requireResult(state: State, index: usize, comptime context: []const u8) Gid {
        return state.results[index].refinement orelse
            std.debug.panic("{s}: result instruction {d} has no refinement", .{ context, index });
    }

    fn requireInst(state: State, inst: usize, comptime context: []const u8) Gid {
        return state.results[inst].refinement orelse
            std.debug.panic("{s}: source instruction {d} has no refinement", .{ context, inst });
    }

    fn requireGlobal(refinements: *Refinements, interned: tag.Interned, comptime context: []const u8) Gid {
        return refinements.getGlobal(interned.ip_idx) orelse
            std.debug.panic("{s}: interned {d} has no global refinement", .{ context, interned.ip_idx });
    }

    /// Trivial copy - no heap allocations to duplicate.
    pub fn copy(self: @This(), allocator: std.mem.Allocator) error{OutOfMemory}!@This() {
        _ = allocator;
        return self;
    }

    /// Hash this analysis state for memoization.
    pub fn hash(self: @This(), hasher: *std.hash.Wyhash) void {
        hasher.update(&.{@intFromEnum(self)});
        switch (self) {
            .allocated => |a| {
                hasher.update(&.{@as(u8, if (a.freed != null) 1 else 0)});
            },
            .stack, .interned, .error_stub, .placeholder => {},
        }
    }

    pub fn alloc(state: State, index: usize, params: tag.Alloc) !void {
        _ = params;
        // Inst contains .pointer = Indirected, set memory_safety on pointer and pointee
        const ptr_idx = state.results[index].refinement.?;
        const stack_ms: MemorySafety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };
        // Paint the pointer itself
        paintSpatialMemory(state.refinements, ptr_idx, stack_ms);
        // Paint the pointee - paintSpatialMemory doesn't traverse pointer.to
        const pointee_gid = state.refinements.at(ptr_idx).pointer.info.to;
        paintSpatialMemory(state.refinements, pointee_gid, stack_ms);
        // Initialize any nested pointer targets to .placeholder (they're unassigned)
        initPointerTargetsPlaceholder(state.refinements, pointee_gid);
    }

    pub fn store(state: State, index: usize, params: tag.Store) !void {
        _ = index;
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;
        if (params.ptr == .inst) try checkPtrUseAfterFree(state, params.ptr);
        // Get ptr instruction index - skip for globals/constants (no memory safety tracking needed)
        const ptr = switch (params.ptr) {
            .inst => |idx| idx,
            .interned, .fnptr => return, // globals/constants - no memory safety tracking
        };
        try releaseEmptiedSlice(state, ptr, params.src);

        const src = switch (params.src) {
            .inst => |idx| idx,
            // For interned sources, mark the immediate destination as .interned ONLY if
            // the destination doesn't already have memory_safety set. If the destination
            // is already marked as .stack (e.g., from alloc), preserve that - the stack
            // location is where the data lives, regardless of the initial value's type.
            .interned => |interned| {
                switch (interned.ty) {
                    .pointer, .@"struct" => {
                        const ptr_refinement_idx = requireInst(state, ptr, "memory_safety.store interned destination");
                        const ptr_ref = refinements.at(ptr_refinement_idx);
                        if (ptr_ref.* == .pointer) {
                            const dest_idx = ptr_ref.pointer.info.to;
                            const dest_ref = refinements.at(dest_idx);
                            initNullSpatialMemory(refinements, dest_idx, .{ .interned = ctx.meta });
                            if (interned.ty == .pointer and dest_ref.* == .pointer) {
                                paintSpatialMemory(refinements, dest_ref.pointer.info.to, .{ .interned = ctx.meta });
                            }
                            initPointerTargetsPlaceholder(refinements, dest_idx);
                        }
                    },
                    else => {},
                }
                return;
            },
            .fnptr => return,
        };

        const src_refinement_idx = requireInst(state, src, "memory_safety.store source");
        const src_refinement = refinements.at(src_refinement_idx);

        const ptr_refinement_idx = requireInst(state, ptr, "memory_safety.store pointer");
        const ptr_ref = refinements.at(ptr_refinement_idx);
        if (ptr_ref.* == .pointer_union) return;
        if (ptr_ref.* != .pointer) return;

        // When storing a pointer with allocation tracking, set name_at_alloc on the pointee
        // This captures the access path (e.g., "container.ptr") for error messages
        if (src_refinement.* == .pointer) {
            // Get the pointee and check if it has allocation tracking
            const pointee_idx = src_refinement.pointer.info.to;
            const pointee = refinements.at(pointee_idx);
            if (getAnalytePtr(pointee).memory_safety) |*ms| {
                if (ms.* == .allocated) {
                    // Set name_at_alloc if not already set
                    if (ms.allocated.name_at_alloc == null) {
                        ms.allocated.name_at_alloc = ctx.buildPathName(results, refinements, ptr);
                    }
                }
            }
        }

        // For struct stores, copy memory_safety state from source fields to destination fields.
        // tag.Store updates .to references to share targets, but analyte state also needs copying.
        // Without this, destination fields keep their original memory_safety (e.g., .stack from alloc)
        // while pointing to source regions that may have different memory_safety (e.g., .allocated).
        const dest_gid = ptr_ref.pointer.info.to;
        const dest_ref = refinements.at(dest_gid);
        if (dest_ref.* == .pointer and src_refinement.* == .pointer) {
            try checkPointerSlotClobber(state, dest_gid, src_refinement_idx);
            // A slot on the heap or in a global stays there, wherever the stored pointer was
            const slot_ms = &dest_ref.pointer.analyte.memory_safety;
            if (slot_ms.* == null or (slot_ms.*.? != .allocated and slot_ms.*.? != .interned)) {
                slot_ms.* = src_refinement.pointer.analyte.memory_safety orelse .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };
            }
        }
        if (dest_ref.* == .@"struct" and src_refinement.* == .@"struct") {
            const dest_struct = dest_ref.@"struct";
            const src_struct = src_refinement.@"struct";
            for (dest_struct.fields, src_struct.fields) |dest_field_gid, src_field_gid| {
                copyMemorySafetyRecursive(refinements, dest_field_gid, src_field_gid);
            }
        }

        // NOTE: Allocation escape via in-out arguments is now handled by connectivity
        // tracking - allocations reachable from caller-owned memory are not detected
        // as local leaks.

        // If storing from a parameter, propagate the parameter name_id and location to the destination's stack_ptr
        // Get name_id from the arg tag (name_id on Inst is only set by dbg_var_ptr)
        const src_tag = results[src].inst_tag orelse return;
        const param_name_id = switch (src_tag) {
            .arg => |a| a.name_id,
            else => return,
        };
        // Get the target pointer refinement (created by arg for pointer parameters)
        const tgt_refinement_idx = ptr_refinement_idx;
        const tgt_ptr = &refinements.at(tgt_refinement_idx).pointer;

        const param_meta = Meta{
            .function = ctx.meta.function,
            .file = ctx.meta.file,
            .line = ctx.base_line + 1,
            .column = null,
        };

        // Set parameter name on BOTH the pointer and pointee's memory_safety.
        // checkReturnedStackEscape checks the pointee's memory_safety for stack escape.
        if (tgt_ptr.analyte.memory_safety) |*ms| {
            if (ms.* == .stack) {
                ms.stack.name = .{ .parameter = param_name_id };
                ms.stack.trace = try ctx.traceFromMeta(param_meta);
            }
        }

        // Also set on the pointee
        const pointee_idx = tgt_ptr.info.to;
        const pointee = refinements.at(pointee_idx);
        if (getAnalytePtr(pointee).memory_safety) |*ms| {
            if (ms.* == .stack) {
                ms.stack.name = .{ .parameter = param_name_id };
                ms.stack.trace = try ctx.traceFromMeta(param_meta);
            }
        }
    }

    fn checkPointerSlotClobber(state: State, dest_gid: Gid, src_gid: Gid) !void {
        const refinements = state.refinements;
        const dest_ref = refinements.at(dest_gid);
        const src_ref = refinements.at(src_gid);
        if (dest_ref.* != .pointer or src_ref.* != .pointer) return;

        const old_target = dest_ref.pointer.info.to;
        const new_target = src_ref.pointer.info.to;
        if (old_target == new_target) return;

        const old_ref = refinements.at(old_target);
        const old_ms = switch (old_ref.*) {
            .void, .noreturn, .unimplemented => null,
            else => getAnalytePtr(old_ref).memory_safety,
        } orelse return;
        if (old_ms != .allocated) return;
        const old_alloc = old_ms.allocated;
        if (old_alloc.freed != null or old_alloc.from_caller) return;

        if (hasMatchingAllocation(refinements, new_target, allocationRootGid(old_target, old_alloc))) return;

        const allocator_ref = refinements.at(old_alloc.allocator_gid);
        if (allocator_ref.* == .allocator and allocator_ref.allocator.deinit != null) return;

        return reportMemoryLeak(state.ctx, old_alloc);
    }

    /// Retroactively set variable name on stack for escape detection messages.
    /// The name_id is already set on the instruction by DbgVarPtr.apply().
    /// Set name on BOTH the pointer and pointee's memory_safety - reportStackEscape
    /// checks the pointer's memory_safety.
    pub fn dbg_var_ptr(state: State, index: usize, params: tag.DbgVarPtrParams) !void {
        _ = index;
        const inst = params.ptr orelse return;
        const ptr_idx = requireInst(state, inst, "memory_safety.dbg_var_ptr");
        const ptr_ref = state.refinements.at(ptr_idx);
        if (ptr_ref.* != .pointer) return;

        // Set name on the POINTER's memory_safety (used by reportStackEscape)
        if (ptr_ref.pointer.analyte.memory_safety) |*ms| {
            if (ms.* == .stack) {
                if (ms.stack.name == .other) {
                    ms.stack.name = .{ .variable = params.name_id };
                }
            }
        }

        // Also set on the pointee's memory_safety
        const pointee_idx = ptr_ref.pointer.info.to;
        const pointee = state.refinements.at(pointee_idx);
        const pointee_analyte = getAnalytePtr(pointee);

        if (pointee_analyte.memory_safety) |*ms| {
            if (ms.* == .stack) {
                if (ms.stack.name == .other) {
                    ms.stack.name = .{ .variable = params.name_id };
                }
            }
        }
    }

    /// With unified args, memory safety state is already set up by srcSliceToGidSlice.
    /// For inst args, state was copied from caller. For int_const args, splatInit
    /// sets the initial state. Global pointer tracking for int_const pointers would
    /// need to be added to srcSliceToGidSlice if needed.
    pub fn arg(state: State, index: usize, params: tag.Arg) !void {
        _ = state;
        _ = index;
        _ = params;
        // Nothing to do - state was already set by srcSliceToGidSlice
    }

    /// struct_field_ptr creates a pointer to a field of a struct/union.
    /// Set root_gid on the POINTER to mark it as a derived pointer that cannot be freed directly.
    /// root_gid points to the CONTAINER so field_parent_ptr can recover the parent.
    pub fn struct_field_ptr(state: State, index: usize, params: tag.StructFieldPtr) !void {
        const refinements = state.refinements;
        const ptr_idx = requireResult(state, index, "memory_safety.struct_field_ptr");
        if (refinements.at(ptr_idx).* == .pointer_union) {
            paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{
                .trace = state.ctx.captureTrace(),
                .root_gid = null,
            } });
            return;
        }
        const ptr = &refinements.at(ptr_idx).pointer;

        // Get container from base pointer - only handle instruction bases
        const base_idx: Gid = switch (params.base) {
            .inst => |inst| state.results[inst].refinement orelse {
                // No base refinement - set .stack on result and any nested refinements
                paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
                return;
            },
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse {
                // Interned global - set .interned on result
                interned_init(refinements, ptr_idx);
                return;
            },
            .fnptr => {
                // Constant base - set .interned on result and nested refinements
                interned_init(refinements, ptr_idx);
                return;
            },
        };
        const base_ref = refinements.at(base_idx);
        if (base_ref.* != .pointer) {
            paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            return;
        }

        const container_idx = base_ref.pointer.info.to;
        const container = refinements.at(container_idx);
        switch (container.*) {
            .scalar => {
                setReinterpretedFieldPtrMemory(state, ptr_idx, base_idx);
                return;
            },
            else => {},
        }
        const container_analyte = getAnalytePtr(container);
        // If container has no memory_safety yet, leave result unset too.
        // Store operations will set the correct memory_safety later.
        const container_ms = container_analyte.memory_safety orelse return;

        // Create memory_safety for the pointer with root_gid pointing to container
        const container_gid = container.getGid();
        ptr.analyte.memory_safety = switch (container_ms) {
            .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = container_gid } },
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
                .root_gid = container_gid,
            } },
            .interned => |g| .{ .interned = g },
            .error_stub => {
                paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
                return;
            },
            .placeholder => std.debug.panic("placeholder in struct_field_ptr - container not initialized", .{}),
        };

        // Also ensure memory_safety is set on the pointee (the field).
        // This handles the case where the field was just created via typeToRefinement
        // (e.g., accessing an inactive union field for the first time).
        // Match the container's memory_safety type.
        switch (container_ms) {
            // A field of the caller's struct belongs to the caller too, so a function can return its address
            .stack => |s| paintSpatialMemory(refinements, ptr.info.to, .{ .stack = .{ .trace = s.trace, .root_gid = null } }),
            .interned => |g| paintSpatialMemory(refinements, ptr.info.to, .{ .interned = g }),
            .allocated => |a| {
                // For allocated containers, fields are part of the allocation
                // Leave unset - the allocation tracking handles this
                if (!base_ref.pointer.info.dangling) return;
                ptr.info.dangling = true;
                const field_ref = refinements.at(ptr.info.to);
                switch (field_ref.*) {
                    .void, .noreturn, .unimplemented => return, // has no state
                    else => {},
                }
                if (getAnalytePtr(field_ref).memory_safety) |*field_ms| {
                    if (field_ms.* == .allocated) field_ms.allocated.partly_freed = a.partly_freed;
                }
            },
            .error_stub => {},
            .placeholder => {}, // Already panicked above
        }
    }

    fn setReinterpretedFieldPtrMemory(state: State, ptr_idx: Gid, base_idx: Gid) void {
        const refinements = state.refinements;
        const ptr_ref = refinements.at(ptr_idx);
        if (ptr_ref.* != .pointer) return;
        const base_ref = refinements.at(base_idx);
        if (base_ref.* != .pointer) return;

        const base_ms = base_ref.pointer.analyte.memory_safety orelse MemorySafety{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };
        const root_gid = base_ref.getGid();
        const field_ms: MemorySafety = switch (base_ms) {
            .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = root_gid } },
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
                .root_gid = root_gid,
            } },
            .interned => |g| .{ .interned = g },
            .error_stub => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = root_gid } },
            .placeholder => std.debug.panic("placeholder in struct_field_ptr - reinterpreted base pointer not initialized", .{}),
        };

        ptr_ref.pointer.analyte.memory_safety = field_ms;
        paintSpatialMemory(refinements, ptr_ref.pointer.info.to, field_ms);
        initPointerTargetsPlaceholder(refinements, ptr_ref.pointer.info.to);
    }

    /// slice_ptr extracts the pointer from a slice.
    /// The resulting pointer is a derived pointer - it cannot be freed directly.
    /// We set root_gid on the pointer to the region, so free detection knows it's derived.
    pub fn slice_ptr(state: State, index: usize, params: tag.SlicePtr) !void {
        const refinements = state.refinements;

        // Get the result pointer
        const ptr_idx = requireResult(state, index, "memory_safety.slice_ptr");
        if (refinements.at(ptr_idx).* == .pointer_union) {
            const result = &refinements.at(ptr_idx).pointer_union;
            if (params.slice) |slice_inst| {
                if (state.results[slice_inst].refinement) |slice_gid| {
                    switch (refinements.at(slice_gid).*) {
                        .pointer => |source_slice| result.analyte.memory_safety = source_slice.analyte.memory_safety,
                        .pointer_union => |source_slice| result.analyte.memory_safety = source_slice.analyte.memory_safety,
                        else => {},
                    }
                }
            }
            if (result.analyte.memory_safety == null) {
                result.analyte.memory_safety = .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } };
            }
            return;
        }
        const ptr = &refinements.at(ptr_idx).pointer;

        if (params.slice) |slice_inst| {
            if (state.results[slice_inst].refinement) |slice_gid| {
                const slice_ref = refinements.at(slice_gid);
                if (slice_ref.* == .pointer) {
                    ptr.analyte.memory_safety = slice_ref.pointer.analyte.memory_safety orelse .{ .stack = .{
                        .trace = state.ctx.captureTrace(),
                        .root_gid = null,
                    } };
                    return;
                }
            }
        }

        // Get the region this pointer points to
        const region_idx = ptr.info.to;
        const region = refinements.at(region_idx);
        if (region.getMultiplicity() != .region and ptr.info.raw_bytes == null) {
            paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            return;
        }

        // Get the region's memory_safety - if none, set .interned (static data)
        const region_ms = getAnalytePtrConst(region).memory_safety orelse {
            // Interned slice (string literal, etc.) - set .interned
            interned_init(refinements, ptr_idx);
            return;
        };

        // Create memory_safety for the pointer with root_gid pointing to the region
        const region_gid = region.getGid();
        ptr.analyte.memory_safety = switch (region_ms) {
            .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = region_gid } },
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
                .root_gid = region_gid,
            } },
            .interned => |g| .{ .interned = g },
            .error_stub => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = region_gid } },
            // Region has placeholder - the pointee is uninitialized, but the pointer VALUE
            // itself lives on the stack. The pointee's placeholder state is already tracked
            // on the region; accessing the pointee will be caught by other safety checks.
            .placeholder => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = region_gid } },
        };
    }

    /// The result can point into any of the targets of `src`, so it can't be freed.
    fn setDerivedFromUnion(state: State, result_gid: Gid, src: tag.Src) void {
        // Only an instruction can have several candidates
        const src_gid = requireInst(state, src.inst, "memory_safety.setDerivedFromUnion");
        state.refinements.at(result_gid).pointer_union.analyte.memory_safety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = src_gid,
        } };
    }

    /// slice_field_ptr (ptr_slice_ptr_ptr, ptr_slice_len_ptr) extracts a pointer to a slice component.
    /// For ptr_slice_ptr_ptr: takes *[]T and returns *[*]T (pointer to the .ptr field)
    /// For ptr_slice_len_ptr: takes *[]T and returns *usize (pointer to the .len field)
    /// The result is a pointer INTO the slice, so memory_safety should be inherited from the
    /// source pointer (which points to the slice field in a struct).
    pub fn slice_field_ptr(state: State, index: usize, params: tag.SliceFieldPtr) !void {
        const refinements = state.refinements;

        // Get the result pointer
        const ptr_idx = requireResult(state, index, "memory_safety.slice_field_ptr");
        if (refinements.at(ptr_idx).* == .pointer_union) return setDerivedFromUnion(state, ptr_idx, params.src);
        const ptr = &refinements.at(ptr_idx).pointer;

        // Get the source pointer (pointer to slice)
        const src_idx: Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement orelse {
                paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
                return;
            },
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse {
                interned_init(refinements, ptr_idx);
                return;
            },
            .fnptr => {
                interned_init(refinements, ptr_idx);
                return;
            },
        };
        const src_ref = refinements.at(src_idx);
        if (src_ref.* != .pointer) {
            // One of several slices, whose lengths aren't tracked
            paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            initPointerTargetsPlaceholder(refinements, ptr_idx);
            return;
        }

        // The source pointer (e.g., from struct_field_ptr) has the memory_safety we need.
        // This tells us where the slice field lives (stack of which function, etc.).
        const src_ms = src_ref.pointer.analyte.memory_safety orelse {
            paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            return;
        };

        // The result is a pointer to a component of the slice (ptr or len).
        // Inherit memory_safety from the source pointer with root_gid pointing to the source.
        const src_gid = src_ref.getGid();
        ptr.analyte.memory_safety = switch (src_ms) {
            .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = src_gid } },
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
                .root_gid = src_gid,
            } },
            .interned => |g| .{ .interned = g },
            .error_stub => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = src_gid } },
            .placeholder => std.debug.panic("placeholder in slice_field_ptr - source not initialized", .{}),
        };
        // Initialize the pointee to .placeholder (it's an unassigned pointer target)
        initPointerTargetsPlaceholder(refinements, ptr_idx);
    }

    /// ptr_add/ptr_sub perform pointer arithmetic on an already-validated source pointer.
    /// tag.PtrAdd is responsible for ensuring the source points to a region.
    pub fn ptr_add(state: State, index: usize, params: tag.PtrAdd) !void {
        setPointerArithmeticMemory(state, index, params);
    }

    /// ptr_sub also produces a derived pointer. It does not prove that pointer
    /// arithmetic has recovered the allocation base.
    pub fn ptr_sub(state: State, index: usize, params: tag.PtrSub) !void {
        setPointerArithmeticMemory(state, index, params);
    }

    fn setPointerArithmeticMemory(state: State, index: usize, params: anytype) void {
        const refinements = state.refinements;

        const ptr_gid: Gid = switch (params.ptr) {
            .inst => |idx| state.results[idx].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse
                return interned_init(refinements, requireResult(state, index, "memory_safety.pointer_arithmetic")), // a constant
            .fnptr => return, // interned constant, can't track
        };
        const ptr_ref = refinements.at(ptr_gid);
        const result_gid = requireResult(state, index, "memory_safety.pointer_arithmetic");
        const result_ref = refinements.at(result_gid);
        const source_analyte = switch (ptr_ref.*) {
            .pointer => |*ptr| &ptr.analyte,
            .pointer_union => |*ptr| &ptr.analyte,
            else => return,
        };
        const result_analyte = switch (result_ref.*) {
            .pointer => |*ptr| &ptr.analyte,
            .pointer_union => |*ptr| &ptr.analyte,
            else => return,
        };

        if (@hasField(@TypeOf(params), "offset_is_zero") and params.offset_is_zero) {
            result_analyte.memory_safety = source_analyte.memory_safety;
            return;
        }

        result_analyte.memory_safety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = ptr_gid,
        } };
    }

    /// field_parent_ptr recovers the parent container pointer from a field pointer.
    /// We use the stored root_gid to reconnect to the original container entity.
    pub fn field_parent_ptr(state: State, index: usize, params: tag.FieldParentPtr) !void {
        const refinements = state.refinements;

        // Initialize memory_safety on the result first. typeToRefinement creates
        // pointer -> struct -> fields, and even if we redirect the pointer to the
        // original parent below, the orphaned struct/field entities need memory_safety
        // set to pass testValid.
        if (state.results[index].refinement) |ref_idx| {
            paintSpatialMemory(refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            const ref = refinements.at(ref_idx);
            if (ref.* == .pointer) {
                paintSpatialMemory(refinements, ref.pointer.info.to, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
                initPointerTargetsPlaceholder(refinements, ref.pointer.info.to);
            }
        }

        const ptr_idx: Gid = switch (params.field_ptr) {
            .inst => |idx| state.results[idx].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return, // interned constant, can't track
        };
        const ptr_ref = refinements.at(ptr_idx);
        if (ptr_ref.* == .pointer_union) {
            // Candidates with conflicting field origins have no origin after the merge;
            // fieldparentptr_safety reports that as an invalid @fieldParentPtr.
            if (ptr_ref.pointer_union.analyte.fieldparentptr_safety == null) return;
            std.debug.panic("field_parent_ptr: recovering parents through a pointer union is not implemented", .{});
        }
        // field_parent_ptr should only receive pointers from codegen
        if (ptr_ref.* != .pointer) std.debug.panic("field_parent_ptr: expected pointer, got {s}", .{@tagName(ptr_ref.*)});

        // Get parent GID from the field pointer's memory_safety.root_gid
        const ms = ptr_ref.pointer.analyte.memory_safety;
        const parent_gid: ?Gid = if (ms) |memory| switch (memory) {
            .stack => |s| s.root_gid,
            .allocated => |a| a.root_gid,
            .interned => |meta| blk: {
                // Global pointer - result should also be .interned. Keep going
                // so origin metadata can reconnect the pointer to the parent.
                if (state.results[index].refinement) |ref_idx| {
                    paintSpatialMemory(refinements, ref_idx, .{ .interned = meta });
                }
                break :blk null;
            },
            .error_stub => return,
            .placeholder => std.debug.panic("placeholder in field_parent_ptr - entity not initialized", .{}),
        } else null;
        const result_idx = requireResult(state, index, "memory_safety.field_parent_ptr");
        const skeleton_parent_gid = refinements.at(result_idx).pointer.info.to;
        const rooted_parent = if (parent_gid) |root_gid| refinements.findByGid(root_gid) else null;
        const origin = ptr_ref.pointer.analyte.fieldparentptr_safety orelse return;
        if (origin.container_type_id != params.type_id or origin.field_index != params.field_index) return;
        const parent_eidx = parentContainer(refinements, ptr_idx, params.type_id, params.field_index, skeleton_parent_gid) orelse
            std.debug.panic("field_parent_ptr: field pointer has no exact parent container", .{});
        if (rooted_parent) |rooted| {
            if (rooted != parent_eidx) {
                std.debug.panic("field_parent_ptr: root_gid parent does not match exact parent container", .{});
            }
        }

        // Update result to point to original parent container
        const result_ptr = &refinements.at(result_idx).pointer;
        result_ptr.info.to = parent_eidx;

        // Copy parent's memory_safety to the result pointer
        // This is now pointing at the root, so root_gid = null
        const parent_analyte = getAnalytePtr(refinements.at(parent_eidx));
        const parent_ms = parent_analyte.memory_safety orelse
            std.debug.panic("memory_safety.field_parent_ptr: parent gid {d} has no memory_safety", .{parent_eidx});
        result_ptr.analyte.memory_safety = switch (parent_ms) {
            .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = null } },
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
                .root_gid = null,
            } },
            .interned => |g| .{ .interned = g },
            .error_stub => return,
            .placeholder => std.debug.panic("placeholder in field_parent_ptr - parent not initialized", .{}),
        };
    }

    fn parentContainer(refinements: *Refinements, field_ptr_gid: Gid, type_id: u32, field_index: usize, skip_gid: ?Gid) ?Gid {
        const field_ptr_ref = refinements.at(field_ptr_gid);
        if (field_ptr_ref.* != .pointer) return null;
        const field_gid = field_ptr_ref.pointer.info.to;
        var exact_match: ?Gid = null;

        for (refinements.list.items, 0..) |*candidate, idx| {
            if (skip_gid != null and idx == skip_gid.?) continue;
            switch (candidate.*) {
                .@"struct" => |s| {
                    if (s.type_id != type_id) continue;
                    if (field_index >= s.fields.len) continue;
                    if (s.fields[field_index] == field_gid) exact_match = @intCast(idx);
                },
                .@"union" => |u| {
                    if (u.type_id != type_id) continue;
                    if (field_index >= u.fields.len) continue;
                    if (u.fields[field_index]) |candidate_field_gid| {
                        if (candidate_field_gid == field_gid) {
                            exact_match = @intCast(idx);
                        }
                    }
                },
                else => {},
            }
        }
        return exact_match;
    }

    fn isFieldPointer(refinements: *Refinements, ptr_gid: Gid) bool {
        const ptr_ref = refinements.at(ptr_gid);
        if (ptr_ref.* != .pointer) return false;
        const origin = ptr_ref.pointer.analyte.fieldparentptr_safety orelse return false;
        _ = parentContainer(refinements, ptr_gid, origin.container_type_id, origin.field_index, null) orelse
            std.debug.panic("field pointer has no exact parent container", .{});
        return true;
    }

    pub fn ret_safe(state: State, index: usize, params: tag.RetSafe) !void {
        _ = index;
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Check for leaks at early return point BEFORE marking allocations as returned.
        // This detects allocations that will become orphaned by this return.
        // Note: function-end leaks are handled by onFinish.
        try checkEarlyReturnLeaks(state, params);

        const src_idx: Gid = switch (params.src) {
            .inst => |idx| results[idx].refinement orelse return,
            // comptime/interned values don't have memory safety tracking - skip
            .interned, .fnptr => return,
        };
        // Check for stack pointer escapes in the return value
        var visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer visited.deinit();
        try checkReturnedStackEscape(refinements, src_idx, ctx, &visited);
    }

    /// Check for memory leaks at an early return point.
    /// Detects allocations made in this function that are not being returned
    /// and will become unreachable after the return.
    ///
    /// Key insight: Only check allocations that are REACHABLE from local variables
    /// (the results array), not all entities in the refinements table. Entities
    /// inside null optionals or error payloads aren't accessible and shouldn't
    /// be considered for leak detection.
    fn checkEarlyReturnLeaks(state: State, params: tag.RetSafe) !void {
        const refinements = state.refinements;
        const results = state.results;
        const ctx = state.ctx;

        // Iterate over local variables (results array) and check for unfreed allocations.
        // This ensures we only check reachable allocations, not ones inside null optionals.
        const local_pointers = try collectLocalPointers(ctx.allocator, results, refinements, ctx.traceDepth());
        defer ctx.allocator.free(local_pointers);
        if (!anyCanLeak(refinements, local_pointers)) return; // most functions end here, and the rest takes long

        // Collect GIDs reachable from the return value (these will be marked as returned)
        var returned_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer returned_reachable.deinit();
        var returned_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer returned_alloc_ids.deinit();

        switch (params.src) {
            .inst => |idx| {
                if (results[idx].refinement) |src_gid| {
                    collectReachableGids(refinements, src_gid, &returned_reachable);
                    var visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
                    defer visited.deinit();
                    collectReachableAllocations(refinements, src_gid, &returned_alloc_ids, &visited);
                }
            },
            // Interned/fnptr returns don't contain allocations
            .interned, .fnptr => {},
        }

        // Collect GIDs reachable from arguments (these belong to caller, not leaks)
        var arg_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_reachable.deinit();
        var arg_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_alloc_ids.deinit();
        var arg_visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_visited.deinit();

        for (results) |inst| {
            const any_tag = inst.inst_tag orelse continue;
            if (any_tag != .arg) continue;
            const arg_gid = inst.refinement orelse continue;
            collectReachableGids(refinements, arg_gid, &arg_reachable);
            collectReachableAllocations(refinements, arg_gid, &arg_alloc_ids, &arg_visited);
        }
        for (results) |inst| {
            const gid = inst.refinement orelse continue;
            if (gid >= state.base_gid) continue;
            collectReachableGids(refinements, gid, &arg_reachable);
            collectReachableAllocations(refinements, gid, &arg_alloc_ids, &arg_visited);
        }

        // Collect GIDs reachable from globals (allocations stored there aren't leaks)
        var global_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_reachable.deinit();
        var global_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_alloc_ids.deinit();
        var global_visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_visited.deinit();

        if (refinements.global_cutoff) |cutoff| {
            for (0..cutoff) |gid_usize| {
                const gid: Gid = @intCast(gid_usize);
                collectReachableGids(refinements, gid, &global_reachable);
                collectReachableAllocations(refinements, gid, &global_alloc_ids, &global_visited);
            }
        }

        for (local_pointers) |local| {
            const pointee_gid = local.to;

            // Skip if pointee is reachable from return value (will be marked as returned)
            if (returned_reachable.contains(pointee_gid)) continue;

            // Skip if pointee is reachable from args (belongs to caller)
            if (arg_reachable.contains(pointee_gid)) continue;

            // Skip if pointee is reachable from globals (stored in global, not a local leak)
            if (global_reachable.contains(pointee_gid)) continue;
            if (local.in_variable and isFromOuterArena(refinements, pointee_gid, &.{ &arg_reachable, &global_reachable })) continue;

            // Check pointee for unfreed allocation
            const pointee = refinements.at(pointee_gid);
            const ms = getMemorySafety(pointee) orelse continue;
            if (ms != .allocated) continue;

            const allocation = ms.allocated;
            const alloc_id = allocationRootGid(pointee_gid, allocation);

            // Skip if already freed, or if it belongs to C code
            if (allocation.freed != null or allocation.from_caller) continue;

            // Check if allocator was deinited (for arena allocators)
            const alloc_ref = refinements.at(allocation.allocator_gid).allocator;
            if (alloc_ref.deinit != null) continue;

            if (returned_alloc_ids.contains(alloc_id)) continue;
            if (arg_alloc_ids.contains(alloc_id)) continue;
            if (hasEquivalentAllocationInSet(refinements, &arg_reachable, allocation)) continue;
            if (global_alloc_ids.contains(alloc_id)) continue;
            if (hasEquivalentAllocationInSet(refinements, &global_reachable, allocation)) continue;

            // Report leak - allocation is orphaned by this early return
            if (alloc_ref.arena_gid != null) {
                return reportArenaLeak(ctx, allocation);
            }
            return reportMemoryLeak(ctx, allocation);
        }
    }

    /// Whether one of the pointers refers to memory that has to be freed still. `orphaned` reports nothing for others.
    fn anyCanLeak(refinements: *Refinements, pointers: []const LocalPointer) bool {
        for (pointers) |pointer| {
            const ms = getMemorySafety(refinements.at(pointer.to)) orelse continue; // not tracked
            if (ms != .allocated or ms.allocated.freed != null or ms.allocated.from_caller) continue;
            if (refinements.at(ms.allocated.allocator_gid).allocator.deinit == null) return true;
        }
        return false;
    }

    fn hasEquivalentAllocationInSet(refinements: *Refinements, gids: *const std.AutoHashMap(Gid, void), allocation: Allocated) bool {
        var it = gids.keyIterator();
        while (it.next()) |gid| {
            if (hasEquivalentAllocation(refinements, gid.*, allocation)) return true;
        }
        return false;
    }

    /// Recursively check for stack pointer escapes in a refinement tree being returned.
    /// This handles pointers, optionals containing pointers, unions containing pointers, and structs.
    /// Note: Allocation tracking uses connectivity - allocations reachable from returned
    /// values are automatically not detected as leaks (no explicit marking needed).
    /// Values can refer to each other, so each one is visited once.
    fn checkReturnedStackEscape(refinements: *Refinements, idx: Gid, ctx: *Context, visited: *std.AutoHashMap(Gid, void)) !void {
        if ((try visited.getOrPut(idx)).found_existing) return;
        const refinement = refinements.at(idx);
        switch (refinement.*) {
            .pointer => |*p| {
                // Check pointee's memory_safety for stack pointer escape.
                // A stack escape occurs when a pointer POINTS TO stack memory, not when the
                // pointer VALUE is on the stack. Loading a pointer from a struct field puts
                // the pointer value on the stack (.stack memory_safety), but if it points to
                // heap memory (.allocated), that's fine to return.
                const pointee_idx = p.info.to;
                const pointee = refinements.at(pointee_idx);
                if (getMemorySafety(pointee)) |ms| {
                    if (ms == .stack) {
                        const sp = ms.stack;
                        const func_name = ctx.currentFunction();
                        const origin = Context.traceLeaf(sp.trace) orelse
                            @panic("stack memory_safety has an empty trace");
                        if (std.mem.eql(u8, origin.function, func_name)) {
                            return reportStackEscape(ms, ctx);
                        }
                    }
                }
                // Also recurse into the pointee to check nested structures
                // (e.g., slices/regions containing pointers)
                try checkReturnedStackEscape(refinements, pointee_idx, ctx, visited);
            },
            .pointer_union => |p| {
                for (p.members) |member| {
                    try checkReturnedStackEscape(refinements, member.to, ctx, visited);
                }
            },
            .optional => |o| {
                // Check inner for pointers
                try checkReturnedStackEscape(refinements, o.to, ctx, visited);
            },
            .errorunion => |e| {
                // Check payload for pointers
                try checkReturnedStackEscape(refinements, e.to, ctx, visited);
            },
            .@"struct" => |s| {
                // Check all fields for pointers
                for (s.fields) |field_idx| {
                    try checkReturnedStackEscape(refinements, field_idx, ctx, visited);
                }
            },
            .@"union" => |u| {
                // Check all fields for pointers
                for (u.fields) |field_idx_opt| {
                    if (field_idx_opt) |field_idx| {
                        try checkReturnedStackEscape(refinements, field_idx, ctx, visited);
                    }
                }
            },
            .hashmap => |h| {
                try checkReturnedStackEscape(refinements, h.metadata_gid, ctx, visited);
                for (h.entries) |entry| {
                    try checkReturnedStackEscape(refinements, entry.key, ctx, visited);
                    try checkReturnedStackEscape(refinements, entry.value, ctx, visited);
                }
            },
            .recursive => |r| if (r.to != 0) try checkReturnedStackEscape(refinements, r.to, ctx, visited),
            .scalar, .allocator, .fnptr, .void, .noreturn, .unimplemented => {},
        }
    }

    /// Called after receiving a return value from a function call.
    /// With connectivity tracking, no action is needed - allocations reachable from
    /// the return value are automatically not detected as leaks by the caller.
    pub fn call_return(refinements: *Refinements, return_gid: Gid) void {
        _ = refinements;
        _ = return_gid;
    }

    /// Check ret_load for stack pointer escapes.
    /// ret_load returns a value through ret_ptr storage - used for large returns (structs, unions).
    /// Allocation tracking uses connectivity - allocations reachable from return value are not leaks.
    pub fn ret_load(state: State, index: usize, params: tag.RetLoad) !void {
        _ = index;
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Get the ret_ptr pointer and its pointee (the struct/union being returned)
        const ptr_refinement_idx = results[params.ptr].refinement orelse
            std.debug.panic("memory_safety.ret_load: ret ptr instruction {d} has no refinement", .{params.ptr});
        const ptr_refinement = refinements.at(ptr_refinement_idx);
        if (ptr_refinement.* != .pointer) return;

        const pointee_idx = ptr_refinement.pointer.info.to;
        const func_name = ctx.currentFunction();

        // Check for stack pointers escaping via struct/union fields
        var visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer visited.deinit();
        try checkStackEscapeRecursive(refinements, pointee_idx, ctx, func_name, &visited);
        // Note: allocation tracking is handled via connectivity - allocations reachable
        // from the returned value are automatically not detected as leaks.
    }

    /// Recursively check refinement tree for escaping stack pointers.
    /// Only checks for stack_ptr escapes - does NOT modify allocation state.
    /// Values can refer to each other, so each one is visited once.
    fn checkStackEscapeRecursive(refinements: *Refinements, idx: Gid, ctx: *Context, func_name: []const u8, visited: *std.AutoHashMap(Gid, void)) !void {
        if ((try visited.getOrPut(idx)).found_existing) return;
        const ref = refinements.at(idx);
        switch (ref.*) {
            .pointer => |p| {
                // For pointers, check if the POINTEE is stack memory from this function.
                // A pointer stored on the stack that points to heap memory is fine to return.
                // The escape is only if the pointer points to stack memory from this function.
                //
                // Check the pointee's memory_safety first.
                const pointee = refinements.at(p.info.to);
                if (getAnalytePtr(pointee).memory_safety) |ms| {
                    if (ms == .stack) {
                        const sp = ms.stack;
                        const origin = Context.traceLeaf(sp.trace) orelse
                            @panic("stack memory_safety has an empty trace");
                        if (std.mem.eql(u8, origin.function, func_name)) {
                            return reportStackEscape(ms, ctx);
                        }
                    }
                }
                // Also recurse into the pointee in case it contains nested pointers
                try checkStackEscapeRecursive(refinements, p.info.to, ctx, func_name, visited);
            },
            .pointer_union => |p| {
                for (p.members) |member| {
                    try checkStackEscapeRecursive(refinements, member.to, ctx, func_name, visited);
                }
            },
            .@"struct" => |s| {
                for (s.fields) |field_idx| {
                    try checkStackEscapeRecursive(refinements, field_idx, ctx, func_name, visited);
                }
            },
            .@"union" => |u| {
                for (u.fields) |field_idx_opt| {
                    if (field_idx_opt) |field_idx| {
                        try checkStackEscapeRecursive(refinements, field_idx, ctx, func_name, visited);
                    }
                }
            },
            .hashmap => |h| {
                try checkStackEscapeRecursive(refinements, h.metadata_gid, ctx, func_name, visited);
                for (h.entries) |entry| {
                    try checkStackEscapeRecursive(refinements, entry.key, ctx, func_name, visited);
                    try checkStackEscapeRecursive(refinements, entry.value, ctx, func_name, visited);
                }
            },
            .optional => |o| try checkStackEscapeRecursive(refinements, o.to, ctx, func_name, visited),
            .errorunion => |e| try checkStackEscapeRecursive(refinements, e.to, ctx, func_name, visited),
            .recursive => |r| if (r.to != 0) try checkStackEscapeRecursive(refinements, r.to, ctx, func_name, visited),
            .scalar, .allocator, .fnptr, .void, .noreturn, .unimplemented => {},
        }
    }

    /// remap_setup handler - handles memory semantics for remap success/failure.
    /// Called by Inst.remap_br via splatRemapSetup BEFORE executing each branch.
    /// - Success branch (is_success=true):
    ///   1. Mark new slice's structure (optional/pointer=stack, region/element=allocated)
    ///   2. Mark old slice's region as freed
    /// - Failure branch (is_success=false):
    ///   1. Mark result structure as stack (null optional return value)
    ///   2. Mark the unreachable region as placeholder (it's a null optional, no valid pointer)
    pub fn remap_setup(
        refinements: *Refinements,
        ctx: *Context,
        is_success: bool,
        old_slice_gid: Gid,
        result_gid: Gid,
    ) void {
        const result_ref = refinements.at(result_gid);
        // Result should be an optional
        if (result_ref.* != .optional) return;

        const new_ptr_gid = result_ref.optional.to;
        const new_ptr_ref = refinements.at(new_ptr_gid);
        // Payload should be a pointer (slice)
        if (new_ptr_ref.* != .pointer) return;
        const new_region_gid = new_ptr_ref.pointer.info.to;

        const stack_ms: MemorySafety = .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } };

        // Paint the optional and pointer as stack values (return value)
        paintSpatialMemory(refinements, result_gid, stack_ms);

        if (is_success) {
            // === SUCCESS BRANCH ===
            const old_slice_ref = refinements.at(old_slice_gid);
            if (old_slice_ref.* == .pointer_union) {
                remapUnionSource(refinements, ctx, old_slice_ref.pointer_union.members, new_region_gid);
                return;
            }
            if (old_slice_ref.* != .pointer) return;

            const old_region_gid = old_slice_ref.pointer.info.to;
            const old_region = refinements.at(old_region_gid);

            const old_analyte = getAnalytePtr(old_region);
            const old_ms = old_analyte.memory_safety orelse
                std.debug.panic("remap_setup: old_ms is null - old slice should have memory_safety", .{});

            switch (old_ms) {
                .allocated => |alloc_info| {
                    // Old slice was allocated - update new region with allocation info
                    // and mark old region as freed.
                    paintSpatialMemory(refinements, new_region_gid, .{
                        .allocated = .{
                            .trace = ctx.captureTrace(),
                            .allocator_gid = alloc_info.allocator_gid,
                            .type_id = alloc_info.type_id,
                            .freed = null,
                            .root_gid = null, // New region is the root
                        },
                    });

                    // Mark old slice's region as freed
                    const free_meta: Free = .{
                        .trace = ctx.captureTrace(),
                        .name_at_free = null, // Name tracking not available in setup
                    };
                    setFreedRecursive(refinements, old_region_gid, free_meta);
                },
                .placeholder, .interned => {
                    // Old slice was unallocated - this success branch is unreachable.
                    // Set error_stub on new region to mark it as phantom memory.
                    paintSpatialMemory(refinements, new_region_gid, .{ .error_stub = {} });
                },
                .stack => {
                    // Remapping stack memory - success branch is unreachable.
                    paintSpatialMemory(refinements, new_region_gid, .{ .error_stub = {} });
                },
                .error_stub => {
                    // Already in error path - propagate
                    paintSpatialMemory(refinements, new_region_gid, .{ .error_stub = {} });
                },
            }
        } else {
            // === FAILURE BRANCH ===
            // The optional is null, so the pointer/region are unreachable.
            // Mark the region as placeholder (unreachable memory behind null optional).
            paintSpatialMemory(refinements, new_region_gid, .{ .placeholder = {} });
        }
    }

    /// Successful remap of a slice with several possible sources. Only an allocated
    /// source can have been remapped: the new region takes over its allocation and
    /// every allocated source is freed. With none, success is unreachable.
    fn remapUnionSource(
        refinements: *Refinements,
        ctx: *Context,
        members: []const Refinements.Refinement.PointerInfo,
        new_region_gid: Gid,
    ) void {
        const free_meta: Free = .{ .trace = ctx.captureTrace(), .name_at_free = null };
        var new_ms: MemorySafety = .{ .error_stub = {} };
        for (members) |member| {
            const old_ms = getAnalytePtr(refinements.at(member.to)).memory_safety orelse
                std.debug.panic("remap_setup: old_ms is null - old slice should have memory_safety", .{});
            if (old_ms != .allocated) continue;
            if (new_ms != .allocated) new_ms = .{
                .allocated = .{
                    .trace = ctx.captureTrace(),
                    .allocator_gid = old_ms.allocated.allocator_gid,
                    .type_id = old_ms.allocated.type_id,
                    .freed = null,
                    .root_gid = null, // New region is the root
                },
            };
            setFreedRecursive(refinements, member.to, free_meta);
        }
        paintSpatialMemory(refinements, new_region_gid, new_ms);
    }

    /// cond_br handler for error path detection.
    /// On error path (false branch of is_non_err), if the errorunion payload carries
    /// allocation metadata, mark that payload subtree as phantom with .error_stub.
    ///
    /// Returns error.BranchCannotRun, before changing anything, for the other branch if it is
    /// known that there is an error. Inst.cond_br handles it.
    pub fn cond_br(state: State, index: usize, params: tag.CondBr) !void {
        const results = state.results;
        const refinements = state.refinements;
        // Branch functions apply cond_br at index 0
        if (index == 0 and checksKnownError(state, params)) {
            state.ctx.known_branches += 1;
            if (params.branch) return error.BranchCannotRun;
        }
        markSkippedHashMapIterator(state, params);

        // Only care about false branch (error path)
        if (params.branch) return;

        // Get condition instruction
        const condition_idx = params.condition_idx orelse return;
        const cond_inst = results[condition_idx];

        // Check if condition is is_non_err
        const cond_tag = cond_inst.inst_tag orelse return;
        if (cond_tag != .is_non_err) return;

        // Get the errorunion being checked
        const src_inst = switch (cond_tag.is_non_err.src) {
            .inst => |i| i,
            else => return, // Comptime - no tracking needed
        };
        const eu_gid = results[src_inst].refinement orelse
            std.debug.panic("memory_safety.cond_br: errorunion instruction {d} has no refinement", .{src_inst});
        const eu_ref = refinements.at(eu_gid);
        if (eu_ref.* != .errorunion) return;

        const payload_gid = eu_ref.errorunion.to;
        const payload_ref = refinements.at(payload_gid);

        // Skip payloads that don't have analytes (void, etc.)
        switch (payload_ref.*) {
            .void, .noreturn, .unimplemented, .fnptr => return,
            else => {},
        }

        const payload_ms = getAnalytePtr(payload_ref).memory_safety orelse
            std.debug.panic("memory_safety.cond_br: errorunion payload gid {d} has no memory_safety", .{payload_gid});
        if (payload_ms != .allocated and payload_ms != .error_stub) return;

        // On error path, the allocation didn't happen - mark the payload as phantom.
        markPayloadErrorStub(refinements, payload_gid);
    }

    /// Whether a branch condition is the check of an error union that is known to hold an error.
    fn checksKnownError(state: State, params: tag.CondBr) bool {
        const condition_idx = params.condition_idx orelse return false; // comptime condition
        const cond_tag = state.results[condition_idx].inst_tag orelse return false; // result of a call
        if (cond_tag != .is_non_err or cond_tag.is_non_err.src != .inst) return false; // another check, or of a constant
        const checked = state.refinements.at(state.results[cond_tag.is_non_err.src.inst].refinement.?);
        if (checked.* != .errorunion) return false; // not tracked as an error union
        const payload_ms = getMemorySafety(state.refinements.at(checked.errorunion.to)) orelse return false; // e.g. void
        return payload_ms == .error_stub;
    }

    /// Called by Inst.cond_br when the branch for a value can't run, but the code after it is still
    /// analyzed. It has no value to use.
    pub fn branch_cannot_run(state: State, params: tag.CondBr, other_branch_fails: bool) !void {
        _ = other_branch_fails;
        if (!checksKnownError(state, params)) return; // it is about something else
        try Context.printTrace(state.ctx.captureTrace(), state.ctx.writer, "error union unwrap of error path in ", .{});
        return error.ErrorUnionUnwrap;
    }

    /// On the null path of a HashMap iterator's first next(), record that this path
    /// visited none of the entries.
    fn markSkippedHashMapIterator(state: State, params: tag.CondBr) void {
        const condition_idx = params.condition_idx orelse return; // comptime condition
        const cond_tag = state.results[condition_idx].inst_tag orelse return; // not a tracked check
        const src: tag.Src, const null_branch: bool = switch (cond_tag) {
            .is_non_null => |t| .{ t.src, false },
            .is_null => |t| .{ t.src, true },
            else => return,
        };
        if (params.branch != null_branch or src != .inst) return;
        const optional_gid = state.results[src.inst].refinement.?;
        for (state.refinements.list.items) |*ref| {
            if (ref.* != .@"struct") continue;
            const iteration = ref.@"struct".iteration;
            if (iteration == .first and iteration.first == optional_gid) ref.@"struct".iteration = .skipped;
        }
    }

    /// True if this path left a HashMap iterator loop without visiting any entry and
    /// `gid` is held by an entry of that map. The entry exists, so next() cannot have
    /// returned null first: the path says nothing about whether the loop freed `gid`.
    fn heldBySkippedEntries(branch: State, gid: Gid) bool {
        const refinements = branch.refinements;
        var visited = std.AutoHashMap(Gid, void).init(branch.ctx.allocator);
        defer visited.deinit();
        for (refinements.list.items) |ref| {
            if (ref != .@"struct" or ref.@"struct".iteration != .skipped) continue;
            const fields = ref.@"struct".fields;
            // FieldIterator points at the entries; Iterator points at the map.
            const view_gid = switch (fields.len) {
                3 => fields[2],
                2 => fields[0],
                else => std.debug.panic("hashmap iterator has {d} fields", .{fields.len}),
            };
            if (reachesGid(refinements, view_gid, gid, &visited)) return true;
        }
        return false;
    }

    /// True if an entry of a HashMap holds `gid`. A loop over the map frees one entry per run, but which one isn't
    /// tracked, so a path that frees an entry says nothing about the entry of the next run.
    fn heldByHashMap(branch: State, gid: Gid) bool {
        var visited = std.AutoHashMap(Gid, void).init(branch.ctx.allocator);
        defer visited.deinit();
        for (branch.refinements.list.items, 0..) |ref, map_gid| {
            if (ref != .hashmap) continue;
            if (reachesGid(branch.refinements, @intCast(map_gid), gid, &visited)) return true;
        }
        return false;
    }

    fn reachesGid(refinements: *Refinements, from: Gid, target: Gid, visited: *std.AutoHashMap(Gid, void)) bool {
        if (from == target) return true;
        const entry = visited.getOrPut(from) catch @panic("out of memory");
        if (entry.found_existing) return false;
        return switch (refinements.at(from).*) {
            .pointer => |p| reachesGid(refinements, p.info.to, target, visited),
            .pointer_union => |p| for (p.members) |member| {
                if (reachesGid(refinements, member.to, target, visited)) break true;
            } else false,
            .optional => |o| reachesGid(refinements, o.to, target, visited),
            .errorunion => |e| reachesGid(refinements, e.to, target, visited),
            .@"struct" => |s| for (s.fields) |field_gid| {
                if (reachesGid(refinements, field_gid, target, visited)) break true;
            } else false,
            .@"union" => |u| for (u.fields) |maybe_field| {
                const field_gid = maybe_field orelse continue; // inactive variant
                if (reachesGid(refinements, field_gid, target, visited)) break true;
            } else false,
            // Only the entries: the map's own storage is not visited by the loop.
            .hashmap => |h| for (h.entries) |e| {
                if (reachesGid(refinements, e.key, target, visited) or
                    reachesGid(refinements, e.value, target, visited)) break true;
            } else false,
            .scalar, .allocator, .fnptr, .recursive, .void, .noreturn, .unimplemented => false,
        };
    }

    /// Recursively mark a payload subtree with .error_stub.
    /// `.error_stub` belongs on payload structure, not on errorunion wrappers.
    fn markPayloadErrorStub(refinements: *Refinements, gid: Gid) void {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        markPayloadErrorStubOnce(refinements, gid, &followed);
    }

    fn markPayloadErrorStubOnce(refinements: *Refinements, gid: Gid, followed: *Refinements.Followed) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .pointer => |*p| {
                p.analyte.memory_safety = .{ .error_stub = {} };
                if (followed.isFirst(p.info.to)) markPayloadErrorStubOnce(refinements, p.info.to, followed);
            },
            .pointer_union => |*p| {
                p.analyte.memory_safety = .{ .error_stub = {} };
                for (p.members) |*member| {
                    if (followed.isFirst(member.to)) markPayloadErrorStubOnce(refinements, member.to, followed);
                }
            },
            .scalar => |*s| s.analyte.memory_safety = .{ .error_stub = {} },
            .hashmap => |*h| h.analyte.memory_safety = .{ .error_stub = {} },
            .@"struct" => |*st| {
                st.analyte.memory_safety = .{ .error_stub = {} };
                for (st.fields) |field_gid| {
                    markPayloadErrorStubOnce(refinements, field_gid, followed);
                }
            },
            .@"union" => |*u| {
                u.analyte.memory_safety = .{ .error_stub = {} };
                for (u.fields) |field_opt| {
                    if (field_opt) |field_gid| {
                        markPayloadErrorStubOnce(refinements, field_gid, followed);
                    }
                }
            },
            .optional => |*o| {
                o.analyte.memory_safety = .{ .error_stub = {} };
                markPayloadErrorStubOnce(refinements, o.to, followed);
            },
            .errorunion => |e| {
                markPayloadErrorStubOnce(refinements, e.to, followed);
            },
            .allocator => |*a| a.analyte.memory_safety = .{ .error_stub = {} },
            .fnptr => |*f| f.analyte.memory_safety = .{ .error_stub = {} },
            .recursive => |*r| {
                r.analyte.memory_safety = .{ .error_stub = {} };
                if (r.to != 0) markPayloadErrorStubOnce(refinements, r.to, followed);
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    pub fn init_error_return(refinements: *Refinements, gid: Gid) void {
        const ref = refinements.at(gid);
        if (ref.* != .errorunion) @panic("error return slot is not an error union");
        markPayloadErrorStub(refinements, ref.errorunion.to);
    }

    /// Called on function close to check for memory leaks and stack pointer escapes.
    /// With global refinements, args share entities directly with caller.
    /// Stack pointer escapes through args are detected by checking arg pointees.
    pub fn onFinish(results: []Inst, ctx: *Context, refinements: *Refinements, return_gid: Gid, locals_are_stale: bool) !void {
        const func_name = ctx.currentFunction();
        var visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer visited.deinit();

        // Check for stack pointer escapes via pointer arguments
        // If a pointer arg's pointee contains a stack pointer from this function,
        // it escapes to the caller via the shared global refinements table
        for (results) |inst| {
            // Only check args (instructions with .arg tag)
            const any_tag = inst.inst_tag orelse continue;
            if (any_tag != .arg) continue;
            const idx = inst.refinement orelse continue;
            const refinement = refinements.at(idx);

            // Only check pointer args - scalar args are copied by value
            if (refinement.* != .pointer) continue;

            // Check the pointee for stack pointers
            try checkStackEscapeRecursive(refinements, refinement.pointer.info.to, ctx, func_name, &visited);
        }

        // Check for stack pointer escapes to global variables
        // If a global contains a stack pointer from this function, it escapes
        if (refinements.global_cutoff) |cutoff| {
            for (0..cutoff) |gid_usize| {
                const gid: Gid = @intCast(gid_usize);
                try checkStackEscapeRecursive(refinements, gid, ctx, func_name, &visited);
            }
        }

        // In main (stack depth 1), also check allocations stored in globals.
        const in_main = ctx.traceDepth() == 1 and ctx.exported == null;

        const local_pointers = try collectLocalPointers(ctx.allocator, results, refinements, null);
        defer ctx.allocator.free(local_pointers);
        if (!in_main and !anyCanLeak(refinements, local_pointers)) return; // see checkEarlyReturnLeaks

        // Build set of GIDs reachable from globals (allocations stored there aren't leaks)
        var global_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_reachable.deinit();
        var global_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_alloc_ids.deinit();
        var global_visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer global_visited.deinit();
        if (refinements.global_cutoff) |cutoff| {
            for (0..cutoff) |gid_usize| {
                const gid: Gid = @intCast(gid_usize);
                collectReachableGids(refinements, gid, &global_reachable);
                collectReachableAllocations(refinements, gid, &global_alloc_ids, &global_visited);
            }
        }

        // Build set of GIDs reachable from arguments (belong to caller, not leaks)
        var arg_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_reachable.deinit();
        var arg_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_alloc_ids.deinit();
        var arg_visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer arg_visited.deinit();
        for (results) |inst| {
            const any_tag = inst.inst_tag orelse continue;
            if (any_tag != .arg) continue;
            const arg_gid = inst.refinement orelse continue;
            collectReachableGids(refinements, arg_gid, &arg_reachable);
            collectReachableAllocations(refinements, arg_gid, &arg_alloc_ids, &arg_visited);
        }

        // Build set of allocations reachable from return value (transferred to caller, not leaks).
        // ret_safe/ret_load can copy returned values, so the return slot may contain equivalent
        // allocation metadata under a different GID than the original local result.
        var return_reachable = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer return_reachable.deinit();
        var return_alloc_ids = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer return_alloc_ids.deinit();
        collectReachableGids(refinements, return_gid, &return_reachable);
        var return_visited = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer return_visited.deinit();
        collectReachableAllocations(refinements, return_gid, &return_alloc_ids, &return_visited);

        // Check for memory leaks via splatOrphaned.
        // Build OrphanContext for function_end leak detection
        const orphan_ctx: core.OrphanContext = .{
            .function_end = .{
                .function_name = func_name,
                .meta = ctx.meta,
                .in_main = in_main,
            },
        };

        // Track which pointees we've already checked to avoid duplicate reports
        var checked_pointees = std.AutoHashMap(Gid, void).init(ctx.allocator);
        defer checked_pointees.deinit();

        for (local_pointers) |local| {
            if (locals_are_stale) break; // checked by ret_safe on every path
            const pointee_idx = local.to;

            // Skip if we've already checked this pointee
            if (checked_pointees.contains(pointee_idx)) continue;
            try checked_pointees.put(pointee_idx, {});

            // Skip if pointee is reachable from args (belongs to caller)
            if (arg_reachable.contains(pointee_idx)) continue;

            // Skip if this allocation is reachable from return value (transferred to caller)
            // Check by allocation identity since ret_safe deep-copies values
            const pointee = refinements.at(pointee_idx);

            // Skip pointees that don't have analytes (void, fnptr, etc.)
            // These can't have memory allocations to leak
            switch (pointee.*) {
                .void, .noreturn, .unimplemented, .fnptr => continue,
                else => {},
            }

            if (getAnalytePtrConst(pointee).memory_safety) |ms| {
                if (ms == .allocated) {
                    const alloc_id = allocationRootGid(pointee_idx, ms.allocated);
                    if (arg_alloc_ids.contains(alloc_id)) continue;
                    // Merging return paths copies allocations stored through arguments
                    if (hasEquivalentAllocationInSet(refinements, &arg_reachable, ms.allocated)) continue;
                    if (return_alloc_ids.contains(alloc_id)) continue;
                    if (hasEquivalentAllocationInSet(refinements, &return_reachable, ms.allocated)) continue;
                    if (!in_main and global_alloc_ids.contains(alloc_id)) continue;
                }
            }

            // Skip if pointee is global-reachable (unless in main)
            // In main, even global-reachable allocations must be freed before program exit
            if (!in_main and global_reachable.contains(pointee_idx)) continue;
            if (local.in_variable and isFromOuterArena(refinements, pointee_idx, &.{ &arg_reachable, &global_reachable })) continue;

            // splatOrphaned will check allocation state and report leaks
            if (refinements.at(local.gid).* == .pointer_union) {
                try orphanedTarget(ctx, refinements, refinements, pointee_idx, null, orphan_ctx);
            } else {
                try tag.splatOrphaned(ctx, refinements, refinements, local.gid, null, orphan_ctx);
            }
        }

        // In main, also check allocations stored directly in global entities
        if (in_main) {
            if (refinements.global_cutoff) |cutoff| {
                for (0..cutoff) |gid_usize| {
                    const gid: Gid = @intCast(gid_usize);
                    try checkGlobalAllocationLeaks(refinements, gid, ctx, orphan_ctx, &checked_pointees);
                }
            }
        }
    }

    /// A pointer of a function, and what it points to. A pointer union has one of these for each value.
    const LocalPointer = struct {
        gid: Gid,
        to: Gid,
        /// Only known from the variable that holds it, see `appendVariablePointers`
        in_variable: bool = false,
    };

    /// The pointers that a function has to check for leaks: its results, and what its variables hold. If a loop, a branch
    /// or a called function set a variable, no result has these pointers.
    fn collectLocalPointers(allocator: std.mem.Allocator, results: []const Inst, refinements: *Refinements, max_depth: ?usize) ![]const LocalPointer {
        var pointers: std.ArrayListUnmanaged(LocalPointer) = .empty;
        errdefer pointers.deinit(allocator);
        for (results) |inst| {
            const gid = inst.refinement orelse continue; // an instruction without a result
            const ref = refinements.at(gid);
            if (ref.* == .optional and !inst.is_remap_result) try appendOptionalPointers(allocator, results, refinements, max_depth, gid, &pointers);
            if (ref.* != .pointer) continue; // allocation state is on the pointee
            try pointers.append(allocator, .{ .gid = gid, .to = ref.pointer.info.to });
            if (inst.inst_tag != null and inst.inst_tag.? == .alloc) {
                try appendOptionalPointers(allocator, results, refinements, max_depth, ref.pointer.info.to, &pointers);
                try appendVariablePointers(allocator, results, refinements, max_depth, ref.pointer.info.to, &pointers);
            }

            const array = refinements.at(ref.pointer.info.to);
            if (array.* != .@"struct" or !array.@"struct".hasSeparateElements()) continue;
            const is_local = inst.inst_tag != null and inst.inst_tag.? == .alloc;
            const array_ms = array.@"struct".analyte.memory_safety;
            // Neither a local variable nor on the heap, so somebody else checks it
            if (!is_local and (array_ms == null or array_ms.? != .allocated)) continue;
            try appendHeldPointers(allocator, refinements, ref.pointer.info.to, &pointers);
        }
        return pointers.toOwnedSlice(allocator);
    }

    /// The allocations that a variable holds, e.g. the memory of a list. `max_depth` is like for `appendOptionalPointers`:
    /// after a failed call, the variable has the same state as after one that didn't fail.
    fn appendVariablePointers(allocator: std.mem.Allocator, results: []const Inst, refinements: *Refinements, max_depth: ?usize, gid: Gid, pointers: *std.ArrayListUnmanaged(LocalPointer)) !void {
        const members = switch (refinements.at(gid).*) {
            .pointer => |*p| (&p.info)[0..1],
            .pointer_union => |p| p.members,
            .@"struct" => |s| {
                if (s.is_array) return; // see appendHeldPointers
                for (s.fields) |field_gid| try appendVariablePointers(allocator, results, refinements, max_depth, field_gid, pointers);
                return;
            },
            else => return, // holds no pointer, or it isn't known which one
        };
        for (members) |member| {
            if (member.dangling) continue;
            const ms = getMemorySafety(refinements.at(member.to)) orelse continue; // isn't tracked
            if (ms != .allocated or ms.allocated.freed != null) continue;
            if (ms.allocated.root_gid != null) continue; // a part of an allocation, which something else holds
            if (max_depth) |depth| if (ms.allocated.trace.len() > depth) continue;
            if (heldByNull(allocator, results, refinements, member.to, null)) continue;
            try pointers.append(allocator, .{ .gid = gid, .to = member.to, .in_variable = true });
        }
    }

    /// Whether an allocation is from an arena that the function got from its caller or a global. Such memory is freed with
    /// the arena, so a list in it doesn't need a `deinit`.
    fn isFromOuterArena(refinements: *Refinements, gid: Gid, outer: []const *const std.AutoHashMap(Gid, void)) bool {
        const ms = getMemorySafety(refinements.at(gid)) orelse return false; // not tracked
        if (ms != .allocated) return false;
        const arena_gid = refinements.at(ms.allocated.allocator_gid).allocator.arena_gid orelse return false; // not an arena
        return for (outer) |reachable| {
            if (reachable.contains(ms.allocated.allocator_gid) or reachable.contains(arena_gid)) break true;
        } else false;
    }

    /// The pointers in the optionals of a value. No instruction has them as its result if they were
    /// put into the optional where they were made.
    /// With `max_depth`, allocations that a called function made are left out. A return can be on the path where
    /// that function failed, and then it didn't put them there.
    fn appendOptionalPointers(allocator: std.mem.Allocator, results: []const Inst, refinements: *Refinements, max_depth: ?usize, gid: Gid, pointers: *std.ArrayListUnmanaged(LocalPointer)) !void {
        switch (refinements.at(gid).*) {
            .optional => |o| {
                if (tag.splatPayloadAbsent(refinements, gid)) return; // null here
                const payload = refinements.at(o.to);
                if (payload.* != .pointer) return appendOptionalPointers(allocator, results, refinements, max_depth, o.to, pointers);
                if (max_depth) |depth| {
                    const ms = getMemorySafety(refinements.at(payload.pointer.info.to)) orelse return; // isn't tracked
                    if (ms != .allocated or ms.allocated.trace.len() > depth) return;
                }
                if (heldByNull(allocator, results, refinements, payload.pointer.info.to, null)) return;
                try pointers.append(allocator, .{ .gid = o.to, .to = payload.pointer.info.to });
            },
            .@"struct" => |s| if (!s.hasSeparateElements()) {
                for (s.fields) |field_gid| try appendOptionalPointers(allocator, results, refinements, max_depth, field_gid, pointers);
            },
            else => {}, // holds no optional, or it isn't known which one
        }
    }

    /// True if `gid` doesn't exist on this path: an optional that would hold it is null, and nothing else surely
    /// holds it. A null check only marks the value it loaded, so the variable still counts as unknown.
    /// With `shared_len`, the results aren't those of this path. Only entities before it are the same in both.
    fn heldByNull(allocator: std.mem.Allocator, results: []const Inst, refinements: *Refinements, gid: Gid, shared_len: ?Gid) bool {
        var visited = std.AutoHashMap(Gid, void).init(allocator);
        defer visited.deinit();
        const known_null = for (refinements.list.items, 0..) |ref, optional_gid| {
            if (ref != .optional) continue;
            if (!ref.optional.checked_null and !tag.splatPayloadAbsent(refinements, @intCast(optional_gid))) continue;
            if (reachesGid(refinements, ref.optional.to, gid, &visited)) break true;
        } else false;
        if (!known_null) return false;

        visited.clearRetainingCapacity();
        for (results) |inst| {
            const root = inst.refinement orelse continue; // an instruction without a result
            if (shared_len) |len| if (root >= len) continue; // a local, which is gone when the path returns
            if (surelyReachesGid(refinements, root, gid, &visited)) return false;
        }
        const cutoff = refinements.global_cutoff orelse return true; // no globals
        for (0..cutoff) |root| {
            if (surelyReachesGid(refinements, @intCast(root), gid, &visited)) return false;
        }
        return true;
    }

    fn heldByNullInBranch(ctx: *Context, comptime merge_tag: anytype, branch: State, gid: Gid) bool {
        if (merge_tag != .early_return) return heldByNull(branch.ctx.allocator, branch.results, branch.refinements, gid, null);
        // `splatMergeEarlyReturns` passes the results from the end of the function for every path. It merges the
        // returned value without telling which entities are shared, so nothing is known about that.
        const shared_len = ctx.merge_base_len orelse return false;
        return heldByNull(branch.ctx.allocator, branch.results, branch.refinements, gid, shared_len);
    }

    /// Like `reachesGid`, but only through optionals that are known to have a value.
    /// A dangling pointer doesn't count: it can be a copy from before a path that freed the memory and set the
    /// optional to null.
    fn surelyReachesGid(refinements: *Refinements, from: Gid, target: Gid, visited: *std.AutoHashMap(Gid, void)) bool {
        if (from == target) return true;
        const entry = visited.getOrPut(from) catch @panic("out of memory");
        if (entry.found_existing) return false;
        return switch (refinements.at(from).*) {
            .pointer => |p| !(p.info.dangling and p.info.to == target) and surelyReachesGid(refinements, p.info.to, target, visited),
            .pointer_union => |p| for (p.members) |member| {
                if (member.dangling and member.to == target) continue;
                if (surelyReachesGid(refinements, member.to, target, visited)) break true;
            } else false,
            .optional => |o| tag.splatPayloadPresent(refinements, from) and surelyReachesGid(refinements, o.to, target, visited),
            .errorunion => false, // can be an error. Code that uses the payload has it as another result.
            .@"struct" => |s| for (s.fields) |field_gid| {
                if (surelyReachesGid(refinements, field_gid, target, visited)) break true;
            } else false,
            .@"union" => |u| for (u.fields) |maybe_field| {
                const field_gid = maybe_field orelse continue; // inactive variant
                if (surelyReachesGid(refinements, field_gid, target, visited)) break true;
            } else false,
            .hashmap => |h| for (h.entries) |e| {
                if (surelyReachesGid(refinements, e.key, target, visited) or
                    surelyReachesGid(refinements, e.value, target, visited)) break true;
            } else false,
            .scalar, .allocator, .fnptr, .recursive, .void, .noreturn, .unimplemented => false,
        };
    }

    /// The pointers in this memory itself, not those in the memory they point to.
    fn appendHeldPointers(allocator: std.mem.Allocator, refinements: *Refinements, gid: Gid, pointers: *std.ArrayListUnmanaged(LocalPointer)) !void {
        switch (refinements.at(gid).*) {
            .pointer => |p| try pointers.append(allocator, .{ .gid = gid, .to = p.info.to }),
            .@"struct" => |s| for (s.fields) |field_gid| try appendHeldPointers(allocator, refinements, field_gid, pointers),
            // An optional can be null on the path that didn't free it, and it isn't known which
            // pointer a pointer union holds. The others aren't in tracked arrays.
            else => {},
        }
    }

    /// Check if a GID (or any reachable entity) contains an unfreed allocation.
    /// Uses splatOrphaned for leak detection.
    fn checkGlobalAllocationLeaks(
        refinements: *Refinements,
        gid: Gid,
        ctx: *Context,
        orphan_ctx: core.OrphanContext,
        checked_pointees: *std.AutoHashMap(Gid, void),
    ) !void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .pointer => |p| {
                // Skip if we've already checked this pointee
                if (!checked_pointees.contains(p.info.to)) {
                    try checked_pointees.put(p.info.to, {});
                    // Use splatOrphaned for this pointer
                    try tag.splatOrphaned(ctx, refinements, refinements, gid, null, orphan_ctx);
                }
                // Recurse to nested pointers
                try checkGlobalAllocationLeaks(refinements, p.info.to, ctx, orphan_ctx, checked_pointees);
            },
            .optional => |o| try checkGlobalAllocationLeaks(refinements, o.to, ctx, orphan_ctx, checked_pointees),
            .errorunion => |e| try checkGlobalAllocationLeaks(refinements, e.to, ctx, orphan_ctx, checked_pointees),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    try checkGlobalAllocationLeaks(refinements, field_gid, ctx, orphan_ctx, checked_pointees);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        try checkGlobalAllocationLeaks(refinements, field_gid, ctx, orphan_ctx, checked_pointees);
                    }
                }
            },
            else => {},
        }
    }

    /// Check if target_gid is reachable from source_gid by traversing refinement links.
    fn isReachableFrom(refinements: *Refinements, target_gid: Gid, source_gid: Gid) bool {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        return isReachableFromInner(refinements, target_gid, source_gid, &followed);
    }

    fn isReachableFromInner(refinements: *Refinements, target_gid: Gid, current_gid: Gid, followed: *Refinements.Followed) bool {
        if (current_gid == target_gid) return true;

        const ref = refinements.at(current_gid);
        return switch (ref.*) {
            .pointer => |p| blk: {
                if (p.analyte.memory_safety) |ms| {
                    const root_gid = switch (ms) {
                        .allocated => |a| a.root_gid,
                        .stack => |s| s.root_gid,
                        .interned, .error_stub, .placeholder => null,
                    };
                    if (root_gid) |root| {
                        if (followed.isFirst(root) and isReachableFromInner(refinements, target_gid, root, followed)) {
                            break :blk true;
                        }
                    }
                }
                break :blk followed.isFirst(p.info.to) and isReachableFromInner(refinements, target_gid, p.info.to, followed);
            },
            .pointer_union => |p| for (p.members) |member| {
                if (followed.isFirst(member.to) and isReachableFromInner(refinements, target_gid, member.to, followed)) break true;
            } else false,
            .optional => |o| isReachableFromInner(refinements, target_gid, o.to, followed),
            .errorunion => |e| isReachableFromInner(refinements, target_gid, e.to, followed),
            .@"struct" => |s| blk: {
                for (s.fields) |field_gid| {
                    if (isReachableFromInner(refinements, target_gid, field_gid, followed)) {
                        break :blk true;
                    }
                }
                break :blk false;
            },
            .@"union" => |u| blk: {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        if (isReachableFromInner(refinements, target_gid, field_gid, followed)) {
                            break :blk true;
                        }
                    }
                }
                break :blk false;
            },
            .hashmap => |h| blk: {
                if (isReachableFromInner(refinements, target_gid, h.metadata_gid, followed)) break :blk true;
                for (h.entries) |entry| {
                    if (isReachableFromInner(refinements, target_gid, entry.key, followed) or
                        isReachableFromInner(refinements, target_gid, entry.value, followed)) break :blk true;
                }
                break :blk false;
            },
            else => false,
        };
    }

    /// Recursively collect all GIDs reachable via .to fields from a starting GID.
    fn collectReachableGids(refinements: *Refinements, gid: Gid, reachable: *std.AutoHashMap(Gid, void)) void {
        if (gid == core.INVALID_GID or gid >= refinements.list.items.len) return;
        // Already visited
        if (reachable.contains(gid)) return;
        reachable.put(gid, {}) catch return;

        const ref = refinements.at(gid);
        switch (ref.*) {
            .pointer => |p| {
                if (p.analyte.memory_safety) |ms| {
                    const root_gid = switch (ms) {
                        .allocated => |a| a.root_gid,
                        .stack => |s| s.root_gid,
                        .interned, .error_stub, .placeholder => null,
                    };
                    if (root_gid) |root| {
                        collectReachableGids(refinements, root, reachable);
                    }
                }
                collectReachableGids(refinements, p.info.to, reachable);
            },
            .pointer_union => |p| {
                for (p.members) |member| collectReachableGids(refinements, member.to, reachable);
            },
            .optional => |o| collectReachableGids(refinements, o.to, reachable),
            .errorunion => |e| collectReachableGids(refinements, e.to, reachable),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    collectReachableGids(refinements, field_gid, reachable);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        collectReachableGids(refinements, field_gid, reachable);
                    }
                }
            },
            .hashmap => |h| {
                collectReachableGids(refinements, h.metadata_gid, reachable);
                for (h.entries) |entry| {
                    collectReachableGids(refinements, entry.key, reachable);
                    collectReachableGids(refinements, entry.value, reachable);
                }
            },
            else => {},
        }
    }

    fn allocationRootGid(gid: Gid, allocation: Allocated) Gid {
        return allocation.root_gid orelse gid;
    }

    fn collectCurrentAllocationRoot(refinements: *Refinements, gid: Gid, allocs: *std.AutoHashMap(Gid, void)) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .void, .noreturn, .unimplemented => return,
            .pointer_union => |p| {
                for (p.members) |member| {
                    if (getAnalytePtrConst(refinements.at(member.to)).memory_safety) |ms| {
                        if (ms == .allocated) allocs.put(allocationRootGid(member.to, ms.allocated), {}) catch return;
                    }
                }
                return;
            },
            else => {},
        }
        const analyte = getAnalytePtrConst(ref);
        if (analyte.memory_safety) |ms| {
            if (ms == .allocated) {
                allocs.put(allocationRootGid(gid, ms.allocated), {}) catch return;
            }
        }
    }


    pub fn collectReachableAllocationsForTest(refinements: *Refinements, gid: Gid, allocs: *std.AutoHashMap(Gid, void)) void {
        var visited = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer visited.deinit();
        collectReachableAllocations(refinements, gid, allocs, &visited);
    }

    /// Recursively collect allocation root GIDs from reachable allocated values. What is in `visited` is in `allocs`.
    fn collectReachableAllocations(
        refinements: *Refinements,
        gid: Gid,
        allocs: *std.AutoHashMap(Gid, void),
        visited: *std.AutoHashMap(Gid, void), // values can refer to each other
    ) void {
        if (gid >= refinements.list.items.len) return;
        if ((visited.getOrPut(gid) catch @panic("out of memory")).found_existing) return;

        const ref = refinements.at(gid);
        collectCurrentAllocationRoot(refinements, gid, allocs);
        switch (ref.*) {
            .pointer => |p| {
                if (p.analyte.memory_safety) |ms| {
                    const root_gid = switch (ms) {
                        .allocated => |a| a.root_gid,
                        .stack => |s| s.root_gid,
                        .interned, .error_stub, .placeholder => null,
                    };
                    if (root_gid) |root| {
                        collectReachableAllocations(refinements, root, allocs, visited);
                    }
                }
                // Check pointee for allocation
                const pointee = refinements.at(p.info.to);
                if (getMemorySafety(pointee)) |ms| {
                    if (ms == .allocated) {
                        allocs.put(allocationRootGid(p.info.to, ms.allocated), {}) catch return;
                    }
                }
                collectReachableAllocations(refinements, p.info.to, allocs, visited);
            },
            .pointer_union => |p| {
                for (p.members) |member| {
                    if (getMemorySafety(refinements.at(member.to))) |ms| {
                        const root_gid = switch (ms) {
                            .allocated => |a| a.root_gid,
                            .stack => |s| s.root_gid,
                            .interned, .error_stub, .placeholder => null,
                        };
                        if (root_gid) |root| collectReachableAllocations(refinements, root, allocs, visited);
                    }
                    collectReachableAllocations(refinements, member.to, allocs, visited);
                }
            },
            .optional => |o| collectReachableAllocations(refinements, o.to, allocs, visited),
            .errorunion => |e| collectReachableAllocations(refinements, e.to, allocs, visited),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    collectReachableAllocations(refinements, field_gid, allocs, visited);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        collectReachableAllocations(refinements, field_gid, allocs, visited);
                    }
                }
            },
            .hashmap => |h| {
                collectReachableAllocations(refinements, h.metadata_gid, allocs, visited);
                for (h.entries) |entry| {
                    collectReachableAllocations(refinements, entry.key, allocs, visited);
                    collectReachableAllocations(refinements, entry.value, allocs, visited);
                }
            },
            else => {},
        }
    }

    /// Check if a refinement at a given GID has the given allocation root.
    /// This is used during branch merge to detect if an allocation is still reachable
    /// through another entity (avoiding false positive leak reports).
    fn hasMatchingAllocation(refinements: *Refinements, gid: Gid, allocation_root_gid: Gid) bool {
        var visited = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer visited.deinit();
        return hasMatchingAllocationInner(refinements, gid, allocation_root_gid, &visited);
    }

    fn hasMatchingAllocationInner(refinements: *Refinements, gid: Gid, allocation_root_gid: Gid, visited: *std.AutoHashMap(Gid, void)) bool {
        if (gid >= refinements.list.items.len) return false;
        if ((visited.getOrPut(gid) catch @panic("out of memory")).found_existing) return false; // values can refer to each other

        const ref = refinements.at(gid);
        switch (ref.*) {
            .void, .noreturn, .unimplemented => return false,
            else => {},
        }
        if (getAnalytePtrConst(ref).memory_safety) |ms| {
            if (ms == .allocated and allocationRootGid(gid, ms.allocated) == allocation_root_gid) {
                return true;
            }
        }
        switch (ref.*) {
            .pointer => |p| {
                if (p.analyte.memory_safety) |ms| {
                    const root_gid = switch (ms) {
                        .allocated => |a| a.root_gid,
                        .stack => |s| s.root_gid,
                        .interned, .error_stub, .placeholder => null,
                    };
                    if (root_gid) |root| {
                        if (hasMatchingAllocationInner(refinements, root, allocation_root_gid, visited)) {
                            return true;
                        }
                    }
                }
                // Check pointee for allocation
                const pointee = refinements.at(p.info.to);
                if (getMemorySafety(pointee)) |ms| {
                    if (ms == .allocated) {
                        if (allocationRootGid(p.info.to, ms.allocated) == allocation_root_gid) {
                            return true;
                        }
                    }
                }
                return hasMatchingAllocationInner(refinements, p.info.to, allocation_root_gid, visited);
            },
            .pointer_union => |p| {
                for (p.members) |member| {
                    if (hasMatchingAllocationInner(refinements, member.to, allocation_root_gid, visited)) return true;
                }
                return false;
            },
            .hashmap => |h| {
                if (hasMatchingAllocationInner(refinements, h.metadata_gid, allocation_root_gid, visited)) return true;
                for (h.entries) |entry| {
                    if (hasMatchingAllocationInner(refinements, entry.key, allocation_root_gid, visited) or
                        hasMatchingAllocationInner(refinements, entry.value, allocation_root_gid, visited)) return true;
                }
                return false;
            },
            .optional => |o| return hasMatchingAllocationInner(refinements, o.to, allocation_root_gid, visited),
            .errorunion => |e| return hasMatchingAllocationInner(refinements, e.to, allocation_root_gid, visited),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    if (hasMatchingAllocationInner(refinements, field_gid, allocation_root_gid, visited)) {
                        return true;
                    }
                }
                return false;
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        if (hasMatchingAllocationInner(refinements, field_gid, allocation_root_gid, visited)) {
                            return true;
                        }
                    }
                }
                return false;
            },
            else => return false,
        }
    }

    fn sameAllocationMetadata(lhs: Allocated, rhs: Allocated) bool {
        return lhs.allocator_gid == rhs.allocator_gid and
            lhs.type_id == rhs.type_id and
            traceEql(lhs.trace, rhs.trace);
    }

    fn traceEql(lhs: Context.Trace, rhs: Context.Trace) bool {
        var lhs_frame = lhs.at(0);
        var rhs_frame = rhs.at(0);
        while (lhs_frame != null and rhs_frame != null) {
            if (!std.meta.eql(lhs_frame.?.data, rhs_frame.?.data)) return false;
            lhs_frame = lhs_frame.?.next();
            rhs_frame = rhs_frame.?.next();
        }
        return lhs_frame == null and rhs_frame == null;
    }

    fn hasEquivalentAllocation(refinements: *Refinements, gid: Gid, allocation: Allocated) bool {
        var visited = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer visited.deinit();
        return hasEquivalentAllocationInner(refinements, gid, allocation, &visited);
    }

    fn hasEquivalentAllocationInner(refinements: *Refinements, gid: Gid, allocation: Allocated, visited: *std.AutoHashMap(Gid, void)) bool {
        if (gid >= refinements.list.items.len) return false;
        if ((visited.getOrPut(gid) catch @panic("out of memory")).found_existing) return false; // values can refer to each other

        const ref = refinements.at(gid);
        switch (ref.*) {
            .void, .noreturn, .unimplemented => return false,
            else => {},
        }
        if (getAnalytePtrConst(ref).memory_safety) |ms| {
            if (ms == .allocated and sameAllocationMetadata(ms.allocated, allocation)) {
                return true;
            }
        }

        return switch (ref.*) {
            .pointer => |p| hasEquivalentAllocationInner(refinements, p.info.to, allocation, visited),
            .pointer_union => |p| blk: {
                for (p.members) |member| {
                    if (hasEquivalentAllocationInner(refinements, member.to, allocation, visited)) break :blk true;
                }
                break :blk false;
            },
            .optional => |o| hasEquivalentAllocationInner(refinements, o.to, allocation, visited),
            .errorunion => |e| hasEquivalentAllocationInner(refinements, e.to, allocation, visited),
            .recursive => |r| r.to != 0 and hasEquivalentAllocationInner(refinements, r.to, allocation, visited),
            .@"struct" => |s| blk: {
                for (s.fields) |field_gid| {
                    if (hasEquivalentAllocationInner(refinements, field_gid, allocation, visited)) break :blk true;
                }
                break :blk false;
            },
            .@"union" => |u| blk: {
                for (u.fields) |maybe_field_gid| {
                    const field_gid = maybe_field_gid orelse continue;
                    if (hasEquivalentAllocationInner(refinements, field_gid, allocation, visited)) break :blk true;
                }
                break :blk false;
            },
            .hashmap => |h| blk: {
                if (hasEquivalentAllocationInner(refinements, h.metadata_gid, allocation, visited)) break :blk true;
                for (h.entries) |entry| {
                    if (hasEquivalentAllocationInner(refinements, entry.key, allocation, visited) or
                        hasEquivalentAllocationInner(refinements, entry.value, allocation, visited)) break :blk true;
                }
                break :blk false;
            },
            .scalar, .allocator, .fnptr, .void, .noreturn, .unimplemented => false,
        };
    }

    /// Get a const pointer to the Analyte for any refinement type that has one.
    fn getAnalytePtrConst(ref: *const Refinements.Refinement) *const Analyte {
        return switch (ref.*) {
            .scalar => |*s| &s.analyte,
            .pointer => |*p| &p.analyte,
            .pointer_union => |*p| &p.analyte,
            .optional => |*o| &o.analyte,
            .errorunion => |*e| &e.analyte,
            .@"struct" => |*st| &st.analyte,
            .recursive => |*rec| &rec.analyte,
            .@"union" => |*un| &un.analyte,
            .allocator => |*a| &a.analyte,
            .hashmap => |*h| &h.analyte,
            .fnptr => |*f| &f.analyte,
            .void, .noreturn, .unimplemented => @panic("no analyte on this type"),
        };
    }

    /// Returns true if the refinement has no memory_safety set (null).
    /// Used by initPointerTargetsPlaceholder to avoid overwriting existing memory_safety.
    fn hasNoMemorySafety(ref: *Refinements.Refinement) bool {
        return switch (ref.*) {
            .scalar => |s| s.analyte.memory_safety == null,
            .pointer => |p| p.analyte.memory_safety == null,
            .pointer_union => |p| p.analyte.memory_safety == null,
            .optional => |o| o.analyte.memory_safety == null,
            .errorunion => |e| e.analyte.memory_safety == null,
            .@"struct" => |s| s.analyte.memory_safety == null,
            .recursive => |rec| rec.analyte.memory_safety == null,
            .@"union" => |u| u.analyte.memory_safety == null,
            .allocator => |a| a.analyte.memory_safety == null,
            .hashmap => |h| h.analyte.memory_safety == null,
            .fnptr => |f| f.analyte.memory_safety == null,
            .void, .noreturn, .unimplemented => true, // No analyte, so no memory_safety
        };
    }

    fn getMemorySafety(ref: *Refinements.Refinement) ?MemorySafety {
        return switch (ref.*) {
            .scalar => |s| s.analyte.memory_safety,
            .pointer => |p| p.analyte.memory_safety,
            .pointer_union => |p| p.analyte.memory_safety,
            .optional => |o| o.analyte.memory_safety,
            .errorunion => |e| e.analyte.memory_safety,
            .@"struct" => |s| s.analyte.memory_safety,
            .recursive => |rec| rec.analyte.memory_safety,
            .@"union" => |u| u.analyte.memory_safety,
            .allocator => |a| a.analyte.memory_safety,
            .hashmap => |h| h.analyte.memory_safety,
            .fnptr => |f| f.analyte.memory_safety,
            .void, .noreturn, .unimplemented => null,
        };
    }

    // =========================================================================
    // Allocation tracking (use-after-free, double-free, memory leak detection)
    // =========================================================================

    /// Get a mutable pointer to the Analyte for any refinement type that has one.
    /// Returns null for types without analytes (void, noreturn, unimplemented).
    fn getAnalytePtr(ref: *Refinements.Refinement) *Analyte {
        return switch (ref.*) {
            .scalar => |*s| &s.analyte,
            .pointer => |*p| &p.analyte,
            .pointer_union => |*p| &p.analyte,
            .optional => |*o| &o.analyte,
            .errorunion => |*e| &e.analyte,
            .@"struct" => |*st| &st.analyte,
            .@"union" => |*u| &u.analyte,
            .recursive => |*r| &r.analyte,
            .allocator => |*a| &a.analyte,
            .hashmap => |*h| &h.analyte,
            .fnptr => |*f| &f.analyte,
            .void, .noreturn, .unimplemented => @panic("refinement type does not have analyte"),
        };
    }

    // =========================================================================
    // Recursive memory_safety propagation helpers
    // =========================================================================

    /// Base allocation info for setAllocatedRecursive (without root_gid, which is computed).
    const AllocatedBase = struct {
        trace: Context.Trace,
        allocator_gid: Gid, // GID of allocator for identity comparison
        type_id: u32, // Type ID for error messages
        root_gid: ?Gid, // Initial root_gid for the root node
    };

    /// Recursively set .freed on all entities with .allocated memory_safety.
    /// This propagates the freed state to all struct/union fields.
    fn setFreedRecursive(refinements: *Refinements, idx: Gid, free_meta: Free) void {
        const ref = refinements.at(idx);
        if (ref.* == .void) return; // a variant without a value

        // Set freed on this entity if it has .allocated
        if (getAnalytePtr(ref).memory_safety) |*ms| {
            if (ms.* == .allocated) {
                ms.allocated.freed = free_meta;
            }
        }

        // Recurse into children (struct fields, union variants, optional/errorunion payload)
        switch (ref.*) {
            .@"struct" => |st| {
                for (st.fields) |field_idx| {
                    setFreedRecursive(refinements, field_idx, free_meta);
                }
            },
            .@"union" => |u| {
                for (u.fields) |field_idx_opt| {
                    if (field_idx_opt) |field_idx| {
                        setFreedRecursive(refinements, field_idx, free_meta);
                    }
                }
            },
            .optional => |o| setFreedRecursive(refinements, o.to, free_meta),
            .errorunion => |e| setFreedRecursive(refinements, e.to, free_meta),
            else => {},
        }
    }

    /// Handle load - detect use-after-free.
    /// Checks the POINTEE's allocation state (via ptr.info.to) for freed status.
    pub fn load(state: State, index: usize, params: tag.Load) !void {
        const refinements = state.refinements;
        const ctx = state.ctx;

        const result_idx = requireResult(state, index, "memory_safety.load");
        const result_ref = refinements.at(result_idx);

        // Get ptr_idx from ptr - untracked interned loads have no memory safety tracking needed
        const ptr_idx: Gid = switch (params.ptr) {
            .inst => |ptr| requireInst(state, ptr, "memory_safety.load pointer"),
            .interned => |interned| requireGlobal(refinements, interned, "memory_safety.load pointer"),
            .fnptr => return, // No memory safety tracking for interned constants
        };
        const ptr_refinement = refinements.at(ptr_idx);

        if (ptr_refinement.* == .pointer_union) {
            for (ptr_refinement.pointer_union.members) |member| {
                try checkLoadPointerInfo(refinements, ctx, member);
            }
            return;
        }
        // Loading through a non-pointer is a bug - we should only load through pointers.
        if (ptr_refinement.* != .pointer) {
            std.debug.panic("memory_safety.load: expected pointer, got {s}", .{@tagName(ptr_refinement.*)});
        }

        // Get the pointee entity via ptr.info.to
        const pointee_idx = ptr_refinement.pointer.info.to;
        const pointee = refinements.at(pointee_idx);
        const pointee_analyte = getAnalytePtr(pointee);

        if (result_ref.* == .pointer) {
            if (pointee.* == .pointer) {
                result_ref.pointer.analyte.memory_safety = pointee.pointer.analyte.memory_safety orelse .{ .stack = .{
                    .trace = ctx.captureTrace(),
                    .root_gid = null,
                } };
            } else if (params.ptr == .interned) {
                paintSpatialMemory(refinements, result_idx, .{ .interned = ctx.meta });
            } else {
                result_ref.pointer.analyte.memory_safety = .{ .stack = .{
                    .trace = ctx.captureTrace(),
                    .root_gid = null,
                } };
            }
        }

        // memory_safety may be null for stack allocations or untracked pointers
        const ms = pointee_analyte.memory_safety orelse return;
        // Only check use-after-free for heap allocations
        if (ms != .allocated) return;

        if (freeSite(ptr_refinement.pointer.info, ms.allocated)) |free_site| {
            return reportUseAfterFree(ctx, ms.allocated, free_site);
        }

        // Check if allocation came from a deinited arena
        if (arenaDeinit(refinements, ms.allocated)) |deinit_meta| {
            return reportUseAfterArenaDeinit(ctx, ms.allocated, deinit_meta);
        }
    }

    fn checkLoadPointerInfo(refinements: *Refinements, ctx: *Context, info: Refinements.Refinement.PointerInfo) !void {
        const pointee = refinements.at(info.to);
        const ms = getAnalytePtr(pointee).memory_safety orelse return;
        if (ms != .allocated) return;
        if (freeSite(info, ms.allocated)) |free_site| return reportUseAfterFree(ctx, ms.allocated, free_site);
        if (arenaDeinit(refinements, ms.allocated)) |deinit_meta| return reportUseAfterArenaDeinit(ctx, ms.allocated, deinit_meta);
    }

    /// Where the arena that memory is from was freed, if it was.
    fn arenaDeinit(refinements: *Refinements, allocated: Allocated) ?Context.Trace {
        // Nothing is known about the allocator of C code. If only one branch got the memory, the entity doesn't exist.
        if (allocated.from_caller) return null;
        // allocator_gid always points to an allocator refinement
        return refinements.at(allocated.allocator_gid).allocator.deinit;
    }

    /// Check a pointer operand for use-after-free (for memory operations)
    fn checkPtrUseAfterFree(state: State, src: tag.Src) !void {
        const refinements = state.refinements;
        const ctx = state.ctx;

        const ptr_gid: Gid = switch (src) {
            .inst => |inst| requireInst(state, inst, "memory_safety.checkPtrUseAfterFree"),
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return, // a constant, which nothing frees
            .fnptr => return,
        };

        const ptr_ref = refinements.at(ptr_gid);
        const infos: []const Refinements.Refinement.PointerInfo = switch (ptr_ref.*) {
            .pointer => &.{ptr_ref.pointer.info},
            .pointer_union => |pointer_union| pointer_union.members,
            else => return,
        };

        for (infos) |info| {
            const pointee = refinements.at(info.to);
            const ms: ?MemorySafety = switch (pointee.*) {
                .scalar => |s| s.analyte.memory_safety,
                .@"struct" => |s| s.analyte.memory_safety,
                .@"union" => |u| u.analyte.memory_safety,
                .pointer => |p| p.analyte.memory_safety,
                .pointer_union => |p| p.analyte.memory_safety,
                .optional => |o| o.analyte.memory_safety,
                .errorunion => |e| e.analyte.memory_safety,
                .recursive => |r| r.analyte.memory_safety,
                .allocator => |a| a.analyte.memory_safety,
                .hashmap => |h| h.analyte.memory_safety,
                .fnptr => |f| f.analyte.memory_safety,
                else => null,
            };

            if (ms == null or ms.? != .allocated) continue;
            const allocated = ms.?.allocated;
            if (freeSite(info, allocated)) |free_site| {
                return reportUseAfterFree(ctx, allocated, free_site);
            }

            // Check if allocation came from a deinited arena
            if (arenaDeinit(refinements, allocated)) |deinit_meta| {
                return reportUseAfterArenaDeinit(ctx, allocated, deinit_meta);
            }
        }
    }

    /// memcpy: copy from src to dest (noalias - no overlap allowed)
    pub fn memcpy(state: State, _: usize, params: tag.Memcpy) !void {
        try checkPtrUseAfterFree(state, params.dest);
        try checkPtrUseAfterFree(state, params.src);

        const src_elem_gid = getRegionElementGid(state, params.src) orelse return;
        const dest_elem_gid = getRegionElementGid(state, params.dest) orelse return;
        copyElementMemorySafety(state.refinements, dest_elem_gid, src_elem_gid);
    }

    /// memmove: copy from src to dest (overlap allowed)
    pub fn memmove(state: State, _: usize, params: tag.Memmove) !void {
        try checkPtrUseAfterFree(state, params.dest);
        try checkPtrUseAfterFree(state, params.src);

        const src_elem_gid = getRegionElementGid(state, params.src) orelse return;
        const dest_elem_gid = getRegionElementGid(state, params.dest) orelse return;
        copyElementMemorySafety(state.refinements, dest_elem_gid, src_elem_gid);
    }

    /// The elements that are copied can point to other memory, but the destination itself stays where it is.
    fn copyElementMemorySafety(refinements: *Refinements, dest_gid: Gid, src_gid: Gid) void {
        const dest_ms = getMemorySafety(refinements.at(dest_gid));
        copyMemorySafetyRecursive(refinements, dest_gid, src_gid);
        if (dest_ms) |ms| paintSpatialMemory(refinements, dest_gid, ms);
    }

    /// memset: set memory to value
    pub fn memset(state: State, _: usize, params: tag.Memset) !void {
        try checkPtrUseAfterFree(state, params.dest);
        // value is not a pointer, no use-after-free check needed
    }

    /// memset_safe: same as memset with safety checks
    pub const memset_safe = memset;

    fn getRegionElementGid(state: State, src: tag.Src) ?Gid {
        const src_gid: Gid = switch (src) {
            .inst => |idx| state.results[idx].refinement orelse return null,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return null,
            .fnptr => return null,
        };
        const ptr_ref = state.refinements.at(src_gid);
        if (ptr_ref.* != .pointer) return null;
        const region_ref = state.refinements.at(ptr_ref.pointer.info.to);
        if (region_ref.getMultiplicity() != .region and ptr_ref.pointer.info.raw_bytes == null) return null;
        return ptr_ref.pointer.info.to;
    }

    /// Handle pointer/slice element pointer access - detect use-after-free for slices.
    /// For slices, the base is pointer → region → element.
    /// This handles both ptr_elem_ptr and slice_elem_ptr (uniform region model).
    pub fn ptr_elem_ptr(state: State, index: usize, params: tag.PtrElemPtr) !void {
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Set memory_safety on result pointer
        const result_ref_idx = requireResult(state, index, "memory_safety.ptr_elem_ptr");
        const result_ref = refinements.at(result_ref_idx);
        if (result_ref.* == .pointer_union) {
            // The result is derived from the base pointer, whichever candidate it holds.
            const base_gid = switch (params.base) {
                .inst => |idx| results[idx].refinement.?,
                // A constant that isn't a tracked global can't be freed
                .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return interned_init(refinements, result_ref_idx),
                .fnptr => unreachable, // a function has no elements
            };
            result_ref.pointer_union.analyte.memory_safety = .{ .stack = .{
                .trace = ctx.captureTrace(),
                .root_gid = base_gid,
            } };
            return checkPtrUseAfterFree(state, params.base);
        }
        if (result_ref.* != .pointer) return;

        const base_ref: Gid = switch (params.base) {
            .inst => |idx| results[idx].refinement orelse {
                // No base refinement - set result to stack
                paintSpatialMemory(refinements, result_ref_idx, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });
                return;
            },
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse {
                // Interned global - set .interned
                interned_init(refinements, result_ref_idx);
                return;
            },
            .fnptr => {
                // Constant - set .interned
                interned_init(refinements, result_ref_idx);
                return;
            },
        };
        const base_refinement = refinements.at(base_ref).*;

        // For slices: base is pointer → region
        if (base_refinement != .pointer) {
            paintSpatialMemory(refinements, result_ref_idx, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });
            return;
        }
        const region_idx = base_refinement.pointer.info.to;
        const region_ref = refinements.at(region_idx);
        if (region_ref.getMultiplicity() != .region and base_refinement.pointer.info.raw_bytes == null) {
            paintSpatialMemory(refinements, result_ref_idx, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });
            return;
        }

        const ms = getAnalytePtrConst(region_ref).memory_safety orelse {
            // Region has no memory_safety - set .interned (likely static data)
            interned_init(refinements, result_ref_idx);
            return;
        };

        // Copy memory_safety from region to result pointer with root_gid set
        switch (ms) {
            .allocated => |a| {
                result_ref.pointer.analyte.memory_safety = .{
                    .allocated = .{
                        .trace = a.trace,
                        .allocator_gid = a.allocator_gid,
                        .type_id = a.type_id,
                        .freed = a.freed,
                        .from_caller = a.from_caller,
                        .root_gid = region_idx, // derived pointer - can't be freed directly
                    },
                };
                if (freeSite(base_refinement.pointer.info, a)) |free_site| {
                    return reportUseAfterFree(ctx, a, free_site);
                }
            },
            .stack => |s| {
                result_ref.pointer.analyte.memory_safety = .{ .stack = .{
                    .trace = s.trace,
                    .root_gid = region_idx,
                } };
            },
            .interned => |g| {
                result_ref.pointer.analyte.memory_safety = .{ .interned = g };
            },
            .error_stub => {
                result_ref.pointer.analyte.memory_safety = .{ .stack = .{
                    .trace = ctx.captureTrace(),
                    .root_gid = region_idx,
                } };
            },
            .placeholder => std.debug.panic("placeholder in slice_elem_ptr - region not initialized", .{}),
        }
    }

    /// Handle array/slice element value access - detect use-after-free for slices.
    /// For slices, the base is pointer → region → element.
    pub fn array_elem_val(state: State, index: usize, params: tag.ArrayElemVal) !void {
        _ = index;
        const refinements = state.refinements;
        const ctx = state.ctx;

        const base_ref: Gid = switch (params.base) {
            .inst => |idx| requireInst(state, idx, "memory_safety.array_elem_val base"),
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return, // a constant, which can't be freed
            .fnptr => return, // interned constant, can't track
        };
        const base_refinement = refinements.at(base_ref).*;

        const infos: []const Refinements.Refinement.PointerInfo = switch (base_refinement) {
            .pointer => &.{base_refinement.pointer.info},
            .pointer_union => |pointer_union| pointer_union.members,
            else => return,
        };

        // For slices: every candidate base is pointer -> region.
        for (infos) |info| {
            const region_ref = refinements.at(info.to);
            if (region_ref.getMultiplicity() != .region and info.raw_bytes == null) continue;

            const ms = getAnalytePtrConst(region_ref).memory_safety orelse
                std.debug.panic("memory_safety.array_elem_val: region gid {d} has no memory_safety", .{info.to});
            if (ms != .allocated) continue;

            if (freeSite(info, ms.allocated)) |free_site| {
                return reportUseAfterFree(ctx, ms.allocated, free_site);
            }
        }
    }

    // =========================================================================
    // Error reporting
    // =========================================================================

    fn reportStackEscape(ms: MemorySafety, ctx: *Context) anyerror {
        const sp = ms.stack;
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "stack pointer escape in ", .{});
        switch (sp.name) {
            .variable => |name_id| {
                const name = ctx.getName(name_id);
                try Context.printTrace(sp.trace, ctx.writer, "pointer was for local variable '{s}' in ", .{name});
            },
            .parameter => |name_id| {
                const name = ctx.getName(name_id);
                if (name.len > 0) {
                    try Context.printTrace(sp.trace, ctx.writer, "pointer was for parameter '{s}' created in ", .{name});
                } else {
                    try Context.printTrace(sp.trace, ctx.writer, "pointer was for parameter created in ", .{});
                }
            },
            .other => {
                try Context.printTrace(sp.trace, ctx.writer, "pointer was for stack memory created in ", .{});
            },
        }
        return error.StackPointerEscape;
    }

    /// Format name prefix for allocation error messages.
    /// With name: "'container.ptr' "
    /// Without name: ""
    fn formatNamePrefix(name: ?[]const u8, buf: []u8) []const u8 {
        if (name) |n| {
            return std.fmt.bufPrint(buf, "'{s}' ", .{n}) catch "";
        }
        return "";
    }

    fn reportDoubleFree(ctx: *Context, allocation: Allocated, previous_free: Free) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "double free in ", .{});
        // Use name_at_free for "previously freed" line
        var buf1: [256]u8 = undefined;
        const free_prefix = formatNamePrefix(previous_free.name_at_free, &buf1);
        if (free_prefix.len > 0) {
            try Context.printTrace(previous_free.trace, ctx.writer, "{s}previously freed in ", .{free_prefix});
        } else {
            try Context.printTrace(previous_free.trace, ctx.writer, "previously freed in ", .{});
        }
        if (allocation.from_caller) return reportCallerMemory(ctx, allocation, error.DoubleFree);
        // Use name_at_alloc for "originally allocated" line
        var buf2: [256]u8 = undefined;
        const alloc_prefix = formatNamePrefix(allocation.name_at_alloc, &buf2);
        if (alloc_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}originally allocated in ", .{alloc_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "originally allocated in ", .{});
        }
        return error.DoubleFree;
    }

    fn reportUseAfterFree(ctx: *Context, allocation: Allocated, free_site: Free) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "use after free in ", .{});
        // Use name_at_free for "freed" line
        var buf1: [256]u8 = undefined;
        const free_prefix = formatNamePrefix(free_site.name_at_free, &buf1);
        if (free_prefix.len > 0) {
            try Context.printTrace(free_site.trace, ctx.writer, "{s}freed in ", .{free_prefix});
        } else {
            try Context.printTrace(free_site.trace, ctx.writer, "freed in ", .{});
        }
        if (allocation.from_caller) return reportCallerMemory(ctx, allocation, error.UseAfterFree);
        // Use name_at_alloc for "allocated" line
        var buf2: [256]u8 = undefined;
        const alloc_prefix = formatNamePrefix(allocation.name_at_alloc, &buf2);
        if (alloc_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}allocated in ", .{alloc_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "allocated in ", .{});
        }
        return error.UseAfterFree;
    }

    /// Ends a report about memory that an exported function didn't make itself.
    fn reportCallerMemory(ctx: *Context, allocation: Allocated, err: anyerror) anyerror {
        try Context.printTrace(allocation.trace, ctx.writer, "the memory is from before the call of ", .{});
        return err;
    }

    fn reportUseAfterArenaDeinit(ctx: *Context, allocation: Allocated, deinit_trace: Context.Trace) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "use after free in ", .{});
        try Context.printTrace(deinit_trace, ctx.writer, "arena deinited in ", .{});
        // Use name_at_alloc for "allocated" line
        var buf: [256]u8 = undefined;
        const alloc_prefix = formatNamePrefix(allocation.name_at_alloc, &buf);
        if (alloc_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}allocated in ", .{alloc_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "allocated in ", .{});
        }
        return error.UseAfterFree;
    }

    fn reportMemoryLeak(ctx: *Context, allocation: Allocated) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "memory leak in ", .{});
        var buf: [256]u8 = undefined;
        const name_prefix = formatNamePrefix(allocation.name_at_alloc, &buf);
        if (name_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}allocated in ", .{name_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "allocated in ", .{});
        }
        return error.MemoryLeak;
    }

    fn reportArenaLeak(ctx: *Context, allocation: Allocated) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "arena leak in ", .{});
        var buf: [256]u8 = undefined;
        const name_prefix = formatNamePrefix(allocation.name_at_alloc, &buf);
        if (name_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}allocated in ", .{name_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "allocated in ", .{});
        }
        return error.ArenaLeak;
    }

    fn reportMismatchedAllocator(ctx: *Context, allocation: Allocated, destroy_type_id: u32) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "allocator mismatch in ", .{});
        const alloc_type_name = ctx.getName(allocation.type_id);
        try Context.printTrace(allocation.trace, ctx.writer, "allocated with {s} in ", .{alloc_type_name});
        var buf: [256]u8 = undefined;
        const destroy_type_name = ctx.getName(destroy_type_id);
        const msg = std.fmt.bufPrint(&buf, "freed with {s}\n", .{destroy_type_name}) catch return error.FormatError;
        try ctx.writer.writeAll(msg);
        return error.MismatchedAllocator;
    }

    /// Check if two allocators match (same allocator instance).
    /// Handles both runtime allocators (with GIDs) and comptime allocators (with type_ids).
    fn allocatorsMatch(alloc_gid: ?Gid, alloc_type_id: u32, free_gid: ?Gid, free_type_id: u32) bool {
        if (alloc_gid != null and free_gid != null) {
            // Both runtime allocators - compare by GID
            return alloc_gid.? == free_gid.?;
        } else if (alloc_gid == null and free_gid == null) {
            // Both comptime allocators - compare by type_id
            return alloc_type_id == free_type_id;
        } else {
            // One runtime, one comptime - definitely different
            return false;
        }
    }

    /// Report mismatched allocation method (create vs alloc)
    /// alloc_is_slice: true if allocation was made with alloc (slice)
    /// free_is_slice: true if free was attempted with free (expects slice)
    /// Whether a pointer to one value shows its bytes, which can be freed like a slice.
    fn isByteView(info: Refinements.Refinement.PointerInfo) bool {
        return (info.raw_bytes orelse return false) != .cast; // null for a pointer to what it was made from
    }

    fn reportMethodMismatch(ctx: *Context, allocation: Allocated, alloc_is_slice: bool, free_is_slice: bool) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "allocation method mismatch in ", .{});
        const alloc_method = if (alloc_is_slice) "alloc" else "create";
        const free_method = if (free_is_slice) "free" else "destroy";
        try Context.printTrace(allocation.trace, ctx.writer, "allocated with ", .{});
        try ctx.writer.writeAll(alloc_method);
        try ctx.writer.writeAll(", freed with ");
        try ctx.writer.writeAll(free_method);
        try ctx.writer.writeAll("\n");
        return error.MethodMismatch;
    }

    fn reportFreeStackMemory(ctx: *Context, sp: Stack) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "free of stack memory in ", .{});
        switch (sp.name) {
            .variable => |name_id| {
                const name = ctx.getName(name_id);
                try Context.printTrace(sp.trace, ctx.writer, "pointer is to local variable '{s}' in ", .{name});
            },
            .parameter => |name_id| {
                const name = ctx.getName(name_id);
                try Context.printTrace(sp.trace, ctx.writer, "pointer is to parameter '{s}' in ", .{name});
            },
            .other => {
                try Context.printTrace(sp.trace, ctx.writer, "pointer is to stack memory in ", .{});
            },
        }
        return error.FreeStackMemory;
    }

    fn reportFreeFieldPointer(ctx: *Context, allocation: Allocated) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "free of field pointer in ", .{});
        try Context.printTrace(allocation.trace, ctx.writer, "pointer is to field of allocation from ", .{});
        return error.FreeFieldPointer;
    }

    fn reportFreeFieldPointerStack(ctx: *Context, sp: Stack) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "free of field pointer in ", .{});
        try Context.printTrace(sp.trace, ctx.writer, "pointer is to field of stack allocation from ", .{});
        return error.FreeFieldPointer;
    }

    fn reportFreeGlobalMemory(ctx: *Context) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "free of global/comptime memory in ", .{});
        return error.FreeGlobalMemory;
    }

    // =========================================================================
    // Branch merging
    // =========================================================================

    /// Where the memory that a pointer refers to was freed, on every path or on one that kept the pointer.
    fn freeSite(info: Refinements.Refinement.PointerInfo, allocation: Allocated) ?Free {
        if (allocation.freed) |site| return site;
        return if (info.dangling) allocation.partly_freed else null;
    }

    fn pointerInfos(refinements: *Refinements, gid: Gid) []Refinements.Refinement.PointerInfo {
        return switch (refinements.at(gid).*) {
            .pointer => |*p| (&p.info)[0..1],
            .pointer_union => |p| p.members,
            else => &.{}, // points to nothing
        };
    }

    /// Where a branch freed an entity from before the branches, for merges that don't reach it there.
    fn freedInBranch(ctx: *Context, branch: State, gid: Gid) ?Free {
        const base_len = ctx.merge_base_len orelse return null; // only splatMerge knows which entities are shared
        if (gid >= base_len) return null; // the branch can use this number for something else
        const ms = getMemorySafety(branch.refinements.at(gid)) orelse return null; // isn't tracked
        return if (ms == .allocated) ms.allocated.freed else null;
    }

    /// If a branch freed what this pointer refers to there, remember it in the pointer. The state of the
    /// memory itself can't tell, because the merge takes it for allocated if one path didn't free it.
    fn markDangling(ctx: *Context, refinements: *Refinements, orig_gid: Gid, branches: []const ?State, branch_gids: []const ?Gid) void {
        // Unit tests merge without splatMerge, and all their entities are shared
        const base_len = ctx.merge_base_len orelse refinements.list.items.len;
        for (branches, branch_gids) |branch_opt, gid_opt| {
            const branch = branch_opt orelse continue; // unreachable branch
            const gid = gid_opt orelse continue; // not present in this branch
            for (pointerInfos(branch.refinements, gid)) |*info| {
                if (info.to >= base_len) continue; // made in the branch
                const ms = getMemorySafety(branch.refinements.at(info.to)) orelse continue; // isn't tracked
                if (ms != .allocated) continue;
                const site = ms.allocated.freed orelse (if (info.dangling) ms.allocated.partly_freed else null) orelse continue; // still allocated
                if (heldByHashMap(branch, info.to)) continue;
                const target = switch (refinements.at(info.to).*) {
                    .void, .noreturn, .unimplemented => continue, // has no state
                    else => getAnalytePtr(refinements.at(info.to)),
                };
                if (target.memory_safety == null or target.memory_safety.? != .allocated) continue; // another entity with this number
                target.memory_safety.?.allocated.partly_freed = site;
                info.dangling = true; // for a merge that takes it over from the branch
                for (pointerInfos(refinements, orig_gid)) |*merged| {
                    if (merged.to == info.to) merged.dangling = true;
                }
            }
        }
    }

    /// Merge memory_safety state from N branches for a single node.
    /// Called by tag.splatMerge which handles the tree traversal.
    ///
    /// For loops (merge_tag == .loop):
    /// - Index 0 in branches is the "null case" (loop didn't run / exit path)
    /// - Index 1+ are iteration states
    /// - We ignore index 0 when determining freed state - if ANY iteration freed, mark as freed
    /// - This prevents "loop body freed + exit path didn't free = not freed" false negatives
    pub fn merge(
        ctx: *Context,
        comptime merge_tag: anytype,
        refinements: *Refinements,
        orig_gid: Gid,
        branches: []const ?State,
        branch_gids: []const ?Gid,
    ) !void {
        // A function that frees an argument and returns usually tells its caller, e.g. with an error
        if (merge_tag != .early_return) markDangling(ctx, refinements, orig_gid, branches, branch_gids);
        const orig_ref = refinements.at(orig_gid);
        // A pointer union owns one analyte per possible source. It must retain those
        // source states independently rather than merge them into a single state.
        if (orig_ref.* == .pointer_union) return;

        const orig_analyte = switch (orig_ref.*) {
            .void, .noreturn, .unimplemented => return,
            else => getAnalytePtr(orig_ref),
        };

        const BranchMemorySafety = struct {
            fn first(orig: Gid, branches_: []const ?State, branch_gids_: []const ?Gid) ?MemorySafety {
                _ = orig;
                var fallback: ?MemorySafety = null;
                var error_fallback: ?MemorySafety = null;
                for (branches_, branch_gids_) |branch_opt, branch_gid_opt| {
                    const branch = branch_opt orelse continue;
                    const branch_gid = branch_gid_opt orelse continue;
                    const branch_ref = branch.refinements.at(branch_gid);
                    const branch_analyte = switch (branch_ref.*) {
                        .void, .noreturn, .unimplemented, .pointer_union => continue,
                        else => getAnalytePtr(branch_ref),
                    };
                    const ms = branch_analyte.memory_safety orelse continue;
                    if (ms == .allocated) return ms;
                    if (merge_tag == .early_return and ms == .error_stub) {
                        if (error_fallback == null) error_fallback = ms;
                        continue;
                    }
                    if (fallback == null) fallback = ms;
                }
                return fallback orelse error_fallback;
            }
        };

        // Handle allocation freed state merging
        // If original has an unfreed allocation, check if branches freed it
        if (orig_analyte.memory_safety) |*orig_ms| {
            switch (orig_ms.*) {
                .placeholder => {
                    // Placeholder means the entity was uninitialized before branches.
                    // If branches have meaningful values (e.g., from br setting block result),
                    // copy the first branch's memory_safety to orig.
                    if (BranchMemorySafety.first(orig_gid, branches, branch_gids)) |branch_ms| {
                        if (branch_ms != .placeholder) {
                            orig_ms.* = branch_ms;
                        }
                    }
                },
                .allocated => |*orig_alloc| {
                    if (orig_alloc.freed == null) {
                        // Both loop and normal branch merges use the same logic:
                        // require ALL paths to free. For loops, we only receive br_states
                        // (exit paths), so the semantics are the same as normal branches,
                        // except for impossible exits from HashMap iterator loops.
                        var all_freed = true;
                        var first_freed: ?Free = null;

                        for (branches, branch_gids) |branch_opt, branch_gid_opt| {
                            // Null branch = unreachable path (e.g., unreach in cold branch)
                            const branch = branch_opt orelse continue;
                            // Entity may not exist in all branches during recursive merge traversal
                            const branch_gid = branch_gid_opt orelse {
                                // The branch can have freed it and set the optional that held it to null
                                if (first_freed == null) first_freed = freedInBranch(ctx, branch, orig_gid);
                                continue;
                            };
                            const branch_ref = branch.refinements.at(branch_gid);
                            const branch_analyte = switch (branch_ref.*) {
                                .void, .noreturn, .unimplemented, .pointer_union => continue,
                                else => getAnalytePtr(branch_ref),
                            };
                            // Branch may have different memory_safety state (e.g., null branch has null)
                            // Only check freed state if branch also has .allocated
                            const branch_ms = branch_analyte.memory_safety orelse {
                                all_freed = false;
                                continue;
                            };
                            if (branch_ms != .allocated) {
                                all_freed = false;
                                continue;
                            }
                            if (branch_ms.allocated.freed) |freed| {
                                if (first_freed == null) {
                                    first_freed = freed;
                                }
                            }
                        }

                        // If all branches freed, propagate freed state. Finding out whether the memory exists in
                        // those that didn't takes long, so only do it if the answer matters.
                        if (all_freed and first_freed != null and
                            !anyBranchKeeps(ctx, merge_tag, branches, branch_gids))
                        {
                            orig_alloc.freed = first_freed;
                        }
                        // Note: if only some branches freed, that's a leak in the
                        // non-freeing branch - onFinish will detect this
                    }
                },
                .stack, .interned => {
                    // For return slot merges: the original may have placeholder .stack/.interned
                    // from splatInit, while branches have the actual returned value's
                    // memory_safety. Take the branch's value if it exists.
                    if (BranchMemorySafety.first(orig_gid, branches, branch_gids)) |ms| {
                        orig_analyte.memory_safety = ms;
                    }
                },
                .error_stub => {}, // unwrap_errunion_payload rejects this at the tag layer
            }
        } else {
            // Original has no memory_safety - copy from first branch that has it
            if (BranchMemorySafety.first(orig_gid, branches, branch_gids)) |ms| {
                orig_analyte.memory_safety = ms;
            }
        }
    }

    /// Whether an allocation still exists in a branch that didn't free it. It doesn't if only an optional that is null
    /// there, or an entry that a loop skipped, would hold it. All branches that have it have `.allocated`.
    fn anyBranchKeeps(ctx: *Context, comptime merge_tag: anytype, branches: []const ?State, branch_gids: []const ?Gid) bool {
        for (branches, branch_gids) |branch_opt, branch_gid_opt| {
            const branch = branch_opt orelse continue; // unreachable path
            const gid = branch_gid_opt orelse continue; // doesn't exist in this branch, see merge
            const ref = branch.refinements.at(gid);
            switch (ref.*) {
                .void, .noreturn, .unimplemented, .pointer_union => continue, // has no state, see merge
                else => {},
            }
            if (getAnalytePtr(ref).memory_safety.?.allocated.freed != null) continue;
            if (merge_tag == .loop and heldBySkippedEntries(branch, gid)) continue;
            if (!heldByNullInBranch(ctx, merge_tag, branch, gid)) return true;
        }
        return false;
    }

    /// Handle orphaned entities detected during branch merge or function end.
    /// An orphaned entity was created but is no longer reachable.
    /// If the orphaned entity is a pointer to an unfreed allocation, report a leak.
    ///
    /// For branch_merge: entities that "fall off" during if/else/switch/loop merge
    /// For function_end: entities not reachable from roots at function exit
    pub fn orphaned(
        ctx: *Context,
        refinements: *Refinements,
        orphan_refinements: *Refinements,
        gid: Gid,
        copied_from_branch: ?*const std.AutoHashMap(Gid, void),
        orphan_ctx: core.OrphanContext,
    ) !void {
        const ref = orphan_refinements.at(gid);

        // Only check pointers - allocation state is on the pointee
        if (ref.* != .pointer) return;

        return orphanedTarget(ctx, refinements, orphan_refinements, ref.pointer.info.to, copied_from_branch, orphan_ctx);
    }

    /// Like `orphaned`, for what the pointer points to
    fn orphanedTarget(
        ctx: *Context,
        refinements: *Refinements,
        orphan_refinements: *Refinements,
        pointee_idx: Gid,
        copied_from_branch: ?*const std.AutoHashMap(Gid, void),
        orphan_ctx: core.OrphanContext,
    ) !void {
        // For branch_merge: If the pointee was copied to the parent table, the allocation is not truly orphaned.
        // This happens when we store an allocation into a struct field - the field's .to gets
        // updated to point to the allocation, and during merge we copy the allocation (pointee)
        // but not the intermediate pointer. The pointer is "orphaned" but its allocation lives on.
        if (copied_from_branch) |cfb| {
            if (cfb.contains(pointee_idx)) return;
        }

        const pointee = orphan_refinements.at(pointee_idx);
        const pointee_analyte = getAnalytePtr(pointee);

        // Check pointee's memory_safety for allocation state
        const ms = pointee_analyte.memory_safety orelse return;
        if (ms != .allocated) return;

        const allocation = ms.allocated;

        // If allocation is already freed, not a leak. What C code made isn't either.
        if (allocation.freed != null or allocation.from_caller) return;

        // Check if allocator was deinited (for arena allocators)
        // The allocator GID is stable, so we can check directly.
        const alloc_ref = orphan_refinements.at(allocation.allocator_gid).allocator;
        if (alloc_ref.deinit != null) return;

        // For branch_merge: Check if an allocation using the same allocator exists in entities that are
        // still reachable after merge. This includes:
        // 1. Entities in copied_from_branch (explicitly copied to parent)
        // 2. Entities with GID < base_len (existed before branch, still reachable)
        // 3. Entities reachable through pointers that were updated during branch
        //
        // When we copy entities during branch operations, the copies inherit .allocated memory_safety.
        // If ANY entity using the same allocator is still reachable, it's not a leak.
        if (orphan_ctx == .branch_merge) {
            const base_len = orphan_ctx.branch_merge.base_len;
            const allocation_root_gid = allocationRootGid(pointee_idx, allocation);
            // Check if this allocation root is represented in any entity that was copied to parent
            if (copied_from_branch) |cfb| {
                var it = cfb.keyIterator();
                while (it.next()) |copied_gid| {
                    if (hasMatchingAllocation(orphan_refinements, copied_gid.*, allocation_root_gid)) {
                        return;
                    }
                }
            }

            // Check entities in the PARENT refinements after merge. Merge-created
            // parent values can live at or above base_len and still be the path
            // by which this branch allocation remains reachable.
            for (0..refinements.list.items.len) |parent_gid| {
                if (hasMatchingAllocation(refinements, @intCast(parent_gid), allocation_root_gid) or
                    hasEquivalentAllocation(refinements, @intCast(parent_gid), allocation))
                {
                    return;
                }
            }

            // Also check in orphan_refinements (branch) - allocations stored through
            // argument pointers update the branch's copy of the argument entity
            for (0..base_len) |pre_gid| {
                if (hasMatchingAllocation(orphan_refinements, @intCast(pre_gid), allocation_root_gid) or
                    hasEquivalentAllocation(orphan_refinements, @intCast(pre_gid), allocation))
                {
                    return;
                }
            }
        }

        // Report leak with context-appropriate message
        const is_arena = alloc_ref.arena_gid != null;
        return reportMemoryLeakWithContext(ctx, allocation, orphan_ctx, is_arena);
    }

    /// Report a memory leak with context about how/where it was detected.
    fn reportMemoryLeakWithContext(ctx: *Context, allocation: Allocated, orphan_ctx: core.OrphanContext, is_arena: bool) anyerror {
        const leak_type = if (is_arena) "arena leak" else "memory leak";

        switch (orphan_ctx) {
            .branch_merge => |bm| {
                const branch_name = switch (bm.branch_type) {
                    .cond_br => "if/else",
                    .switch_br => "switch",
                    .loop => "loop",
                    .loop_switch_br => "labeled switch",
                };
                try bm.meta.print(ctx.writer, "{s} detected at {s} merge in ", .{ leak_type, branch_name });
            },
            .function_end => {
                // Use same format as old reportMemoryLeak for compatibility
                try Context.printTrace(ctx.captureTrace(), ctx.writer, "{s} in ", .{leak_type});
            },
        }

        var buf: [256]u8 = undefined;
        const name_prefix = formatNamePrefix(allocation.name_at_alloc, &buf);
        if (name_prefix.len > 0) {
            try Context.printTrace(allocation.trace, ctx.writer, "{s}allocated in ", .{name_prefix});
        } else {
            try Context.printTrace(allocation.trace, ctx.writer, "allocated in ", .{});
        }

        return if (is_arena) error.ArenaLeak else error.MemoryLeak;
    }

    /// Initialize memory_safety based on InitState.
    /// - defined/undefined: Set to .interned (compile-time known location)
    /// - runtime: Leave as null (tag handler sets stack/heap/allocated)
    pub fn init(refinements: *Refinements, gid: Gid, ctx: ?*Context, state: tag.InitState) void {
        _ = ctx;
        switch (state) {
            .defined, .undefined => {
                // Interned/global values have .interned memory_safety
                paintSpatialMemory(refinements, gid, .{ .interned = comptime_interned_meta });
                // Initialize any nested pointer targets to .placeholder (they're unassigned)
                initPointerTargetsPlaceholder(refinements, gid);
            },
            .runtime => {
                // Leave memory_safety as null - tag handler will set it
            },
        }
    }

    /// Initialize memory_safety for comptime/interned values.
    /// These are compile-time constants and should have .interned memory_safety.
    /// This is called when creating entities for interned Src values that are
    /// not tracked globals (e.g., &global_value pointer constants).
    pub fn interned_init(refinements: *Refinements, gid: Gid) void {
        paintSpatialMemory(refinements, gid, .{ .interned = comptime_interned_meta });
        // Initialize any nested pointer targets to .placeholder (they're unassigned)
        initPointerTargetsPlaceholder(refinements, gid);
    }

    /// Initialize memory_safety for the entrypoint's return slot.
    /// The entrypoint (main function) has no tag handler, so we need to explicitly
    /// set stack memory_safety on the return slot created by the generated code.
    pub fn initReturnSlotStack(refinements: *Refinements, gid: Gid, ctx: *Context) void {
        const stack_ms: MemorySafety = .{ .stack = .{
            .trace = ctx.traceFromMeta(.{
                .function = "",
                .file = "<entrypoint>",
                .line = 0,
                .column = 0,
            }) catch @panic("out of memory creating return-slot trace"),
            .root_gid = null,
        } };
        paintSpatialMemory(refinements, gid, stack_ms);
        // Initialize any nested pointer targets to .placeholder (they're unassigned)
        initPointerTargetsPlaceholder(refinements, gid);
    }

    /// Handler for splatInitEntrypointReturnSlot dispatch.
    /// Called by tag.splatInitEntrypointReturnSlot to initialize the entrypoint's return slot.
    pub fn init_entrypoint_return_slot(refinements: *Refinements, gid: Gid, ctx: *Context) void {
        initReturnSlotStack(refinements, gid, ctx);
    }

    /// Handler for splatInitCallReturnSlot dispatch.
    /// Called by tag.splatInitCallReturnSlot to initialize a call's return slot.
    /// The return slot may become orphaned if the callee returns a different GID,
    /// but it still needs valid memory_safety for testValid.
    pub fn init_call_return_slot(refinements: *Refinements, gid: Gid, ctx: *Context) void {
        initReturnSlotStack(refinements, gid, ctx);
    }

    /// Initialize memory_safety on a refinement created from a `.undefined` type wrapper.
    /// Undefined pointers are represented as placeholder pointer values until a real
    /// runtime value is stored into them.
    pub fn init_undefined(refinements: *Refinements, ref: *Refinements.Refinement, meta: Meta) void {
        _ = meta;
        setUndefinedPlaceholder(refinements, ref);
    }

    fn setUndefinedPlaceholder(refinements: *Refinements, ref: *Refinements.Refinement) void {
        const placeholder: MemorySafety = .{ .placeholder = {} };
        switch (ref.*) {
            .scalar => |*s| s.analyte.memory_safety = placeholder,
            .pointer => |*p| {
                p.analyte.memory_safety = placeholder;
                setUndefinedPlaceholder(refinements, refinements.at(p.info.to));
            },
            .pointer_union => |*p| {
                p.analyte.memory_safety = placeholder;
                for (p.members) |member| {
                    setUndefinedPlaceholder(refinements, refinements.at(member.to));
                }
            },
            .optional => |o| {
                ref.optional.analyte.memory_safety = placeholder;
                setUndefinedPlaceholder(refinements, refinements.at(o.to));
            },
            .errorunion => |e| {
                ref.errorunion.analyte.memory_safety = placeholder;
                setUndefinedPlaceholder(refinements, refinements.at(e.to));
            },
            .@"struct" => |s| {
                ref.@"struct".analyte.memory_safety = placeholder;
                for (s.fields) |field_gid| {
                    setUndefinedPlaceholder(refinements, refinements.at(field_gid));
                }
            },
            .@"union" => |u| {
                ref.@"union".analyte.memory_safety = placeholder;
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        setUndefinedPlaceholder(refinements, refinements.at(field_gid));
                    }
                }
            },
            .allocator => |*a| a.analyte.memory_safety = placeholder,
            .hashmap => |*h| h.analyte.memory_safety = placeholder,
            .fnptr => |*f| f.analyte.memory_safety = placeholder,
            .recursive => |r| {
                ref.recursive.analyte.memory_safety = placeholder;
                if (r.to != 0) {
                    setUndefinedPlaceholder(refinements, refinements.at(r.to));
                }
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    /// Dummy Meta for comptime pointer constants (no real source location)
    const comptime_interned_meta = Meta{
        .function = "",
        .file = "<comptime>",
        .line = 0,
        .column = null,
    };

    // =========================================================================
    // Simple operation handlers - set memory_safety to .stack for computed values
    // =========================================================================

    /// Helper to set memory_safety = .stack on a scalar result (computed values live on stack)
    fn setResultStack(state: State, index: usize) void {
        const ref_idx = state.results[index].refinement orelse return;
        state.refinements.at(ref_idx).scalar.analyte.memory_safety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };
    }

    /// Helper to set memory_safety = .stack on a struct and its fields (computed values live on stack)
    fn setStructStack(state: State, index: usize) void {
        const ref_idx = state.results[index].refinement orelse return;
        const stack_ms: MemorySafety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };
        paintSpatialMemory(state.refinements, ref_idx, stack_ms);
    }

    // Simple arithmetic/comparison operations - produce computed scalars
    pub fn bit_and(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn bit_or(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn xor(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn bool_and(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn bool_or(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_eq(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_neq(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_gt(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_gte(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_lt(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_lte(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn ctz(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn clz(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn not(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn trunc(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn sub(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn add(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn mul(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn div(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn mod(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn rem(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn shl(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn shr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn min(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn max(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cmp_vector(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn select(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn reduce(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn transfer_op(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn error_set_has_value(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_err(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_err_ptr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_non_err_ptr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_named_enum_value(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn slice_len(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn get_union_tag(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_non_null(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_null(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_non_null_ptr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_null_ptr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn is_non_err(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn sqrt(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn sin(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn cos(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn tan(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn exp(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn exp2(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn log(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn log2(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn log10(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn floor(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn ceil(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn round(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn trunc_float(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn neg(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn abs(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn popcount(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn byte_swap(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn bit_reverse(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    /// optional_payload_ptr creates a pointer to the payload.
    /// Propagate memory_safety from source pointer (with root_gid for derived pointer tracking).
    pub fn optional_payload_ptr(state: State, index: usize, params: tag.OptionalPayloadPtr) !void {
        const ptr_idx = state.results[index].refinement orelse return;
        if (state.refinements.at(ptr_idx).* == .pointer_union) return setDerivedFromUnion(state, ptr_idx, params.src);
        const ptr = &state.refinements.at(ptr_idx).pointer;

        // Get source pointer's memory_safety and propagate it
        const src_gid: ?Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        if (src_gid) |src| {
            const src_ref = state.refinements.at(src);
            if (src_ref.* == .pointer) {
                if (src_ref.pointer.analyte.memory_safety) |src_ms| {
                    ptr.analyte.memory_safety = switch (src_ms) {
                        .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = src } },
                        .allocated => |a| .{ .allocated = .{
                            .trace = a.trace,
                            .allocator_gid = a.allocator_gid,
                            .type_id = a.type_id,
                            .freed = a.freed,
                            .from_caller = a.from_caller,
                            .root_gid = src,
                        } },
                        .interned => |g| .{ .interned = g },
                        .error_stub => @panic("optional_payload_ptr: error_stub source is not a valid pointer source"),
                        .placeholder => @panic("optional_payload_ptr: placeholder source is not a valid pointer source"),
                    };
                }
            }
        }
    }

    /// unwrap_errunion_payload_ptr creates a pointer to the error union payload.
    /// Propagate memory_safety from source pointer (with root_gid for derived pointer tracking).
    pub fn unwrap_errunion_payload_ptr(state: State, index: usize, params: tag.UnwrapErrunionPayloadPtr) !void {
        const ptr_idx = state.results[index].refinement orelse return;
        const ptr = &state.refinements.at(ptr_idx).pointer;

        // Get source pointer's memory_safety and propagate it
        const src_gid: ?Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        if (src_gid) |src| {
            const src_ref = state.refinements.at(src);
            if (src_ref.* == .pointer) {
                if (src_ref.pointer.analyte.memory_safety) |src_ms| {
                    ptr.analyte.memory_safety = switch (src_ms) {
                        .stack => |s| .{ .stack = .{ .trace = s.trace, .root_gid = src } },
                        .allocated => |a| .{ .allocated = .{
                            .trace = a.trace,
                            .allocator_gid = a.allocator_gid,
                            .type_id = a.type_id,
                            .freed = a.freed,
                            .from_caller = a.from_caller,
                            .root_gid = src,
                        } },
                        .interned => |g| .{ .interned = g },
                        .error_stub => @panic("unwrap_errunion_payload_ptr: error_stub source is not a valid pointer source"),
                        .placeholder => @panic("unwrap_errunion_payload_ptr: placeholder source is not a valid pointer source"),
                    };
                }
            }
        }
    }

    /// Handle ArenaAllocator.init() - creates an ArenaAllocator.
    /// Checks if the child allocator is from a deinited arena.
    pub fn arena_init(state: State, index: usize, params: tag.ArenaInit) !void {
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Check if child allocator is from a deinited arena
        if (params.child_allocator_inst) |child_inst| {
            if (state.results[child_inst].refinement) |child_gid| {
                const child_ref = refinements.at(child_gid);
                // The child allocator could be an .allocator refinement
                if (child_ref.* == .allocator) {
                    // Check if this allocator was deinited
                    if (child_ref.allocator.deinit) |deinit_meta| {
                        return reportAllocAfterDeinit(ctx, deinit_meta);
                    }
                }
            }
        }

        // Initialize memory_safety on the result (ArenaAllocator struct)
        if (state.results[index].refinement) |gid| {
            paintSpatialMemory(refinements, gid, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });
        }
    }

    /// Handle ArenaAllocator.deinit() - marks the arena as deinited.
    /// All allocations made via this arena will be considered freed during leak check.
    pub fn arena_deinit(state: State, index: usize, params: tag.ArenaDeinit) !void {
        _ = index;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Get the argument's refinement GID
        const arg_gid: Gid = blk: {
            if (params.arena_inst) |arena_idx| {
                break :blk state.results[arena_idx].refinement orelse return;
            }
            return;
        };
        const arg_ref = refinements.at(arg_gid);

        // Get the target arena struct GID to mark as deinited.
        // The arg may be either a pointer or a loaded struct.
        const target_arena_gid: Gid = blk: {
            if (arg_ref.* == .pointer) {
                // Direct pointer - use pointee GID as the arena identifier
                break :blk arg_ref.pointer.info.to;
            } else if (arg_ref.* == .@"struct") {
                // Loaded struct - we need to find any allocator whose arena_gid
                // points to a struct with the same type_id
                const target_type_id = arg_ref.@"struct".type_id;
                for (refinements.list.items) |*ref| {
                    if (ref.* == .allocator) {
                        if (ref.allocator.arena_gid) |arena_struct_gid| {
                            const arena_ref = refinements.at(arena_struct_gid);
                            if (arena_ref.* == .@"struct" and arena_ref.@"struct".type_id == target_type_id) {
                                break :blk arena_struct_gid;
                            }
                        }
                    }
                }
                return; // No matching arena found
            } else {
                return;
            }
        };

        // Check for double-deinit by looking for any allocator already deinited
        for (refinements.list.items) |*ref| {
            if (ref.* == .allocator) {
                if (ref.allocator.arena_gid) |arena_struct_gid| {
                    if (arena_struct_gid == target_arena_gid) {
                        if (ref.allocator.deinit) |first_deinit| {
                            return reportDoubleDeinit(ctx, first_deinit);
                        }
                    }
                }
            }
        }

        // Mark ALL allocators that reference this arena as deinited.
        // This handles the case where arena.allocator() is called multiple times,
        // creating multiple allocator refinements that all point to the same arena.
        for (refinements.list.items) |*ref| {
            if (ref.* == .allocator) {
                if (ref.allocator.arena_gid) |arena_struct_gid| {
                    if (arena_struct_gid == target_arena_gid) {
                        ref.allocator.deinit = ctx.captureTrace();
                    }
                }
            }
        }
    }

    /// Find the AllocatorRef refinement that references the given arena struct GID.
    fn findAllocatorForArena(refinements: *Refinements, arena_struct_gid: Gid) ?*Refinements.Refinement.AllocatorRef {
        for (refinements.list.items) |*ref| {
            if (ref.* == .allocator) {
                if (ref.allocator.arena_gid) |agid| {
                    if (agid == arena_struct_gid) {
                        return &ref.allocator;
                    }
                }
            }
        }
        return null;
    }

    fn reportDoubleDeinit(ctx: *Context, first_deinit: Context.Trace) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "double arena deinit in ", .{});
        try Context.printTrace(first_deinit, ctx.writer, "previously deinited in ", .{});
        return error.DoubleDeinit;
    }

    fn reportAllocAfterDeinit(ctx: *Context, deinit_trace: Context.Trace) anyerror {
        try Context.printTrace(ctx.captureTrace(), ctx.writer, "allocation from deinited allocator in ", .{});
        try Context.printTrace(deinit_trace, ctx.writer, "allocator deinited in ", .{});
        return error.AllocAfterDeinit;
    }

    // Overflow operations produce struct { result, overflow_flag }
    pub fn add_with_overflow(state: State, index: usize, params: anytype) !void {
        _ = params;
        setStructStack(state, index);
    }

    pub fn sub_with_overflow(state: State, index: usize, params: anytype) !void {
        _ = params;
        setStructStack(state, index);
    }

    pub fn mul_with_overflow(state: State, index: usize, params: anytype) !void {
        _ = params;
        setStructStack(state, index);
    }

    pub fn shl_with_overflow(state: State, index: usize, params: anytype) !void {
        _ = params;
        setStructStack(state, index);
    }

    /// array_to_slice converts array/many-pointer to slice.
    /// If the source has no memory_safety, the new slice pointer value lives on the
    /// stack, but the underlying region keeps its existing spatial memory.
    pub fn array_to_slice(state: State, index: usize, params: anytype) !void {
        _ = params;
        const refinements = state.refinements;

        const ptr_idx = state.results[index].refinement orelse return;

        // If pointer already has memory_safety, nothing to do (shared from source)
        if (getAnalytePtr(refinements.at(ptr_idx)).memory_safety != null) return;

        // Source had no memory_safety - paint only the top-level pointer.
        // paintSpatialMemory stops at pointer indirection, so the region keeps
        // whatever spatial memory it already has.
        paintSpatialMemory(refinements, ptr_idx, .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } });
    }

    // Simple operations that produce scalar values
    pub fn ret_addr(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn intcast(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    /// aggregate_init creates a struct/array from element values.
    /// Copy memory_safety state from each source element to the corresponding field.
    pub fn aggregate_init(state: State, index: usize, params: tag.AggregateInit) !void {
        const result_gid = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(result_gid);

        switch (result_ref.*) {
            .@"struct" => |s| {
                result_ref.@"struct".analyte.memory_safety = .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } };
                // For structs: copy memory_safety from each source element to corresponding field
                for (s.fields, 0..) |field_gid, i| {
                    if (i >= params.elements.len) {
                        // No source element - field uses default value.
                        // Pointer fields default to comptime values (empty slice, null, etc.) -> .interned
                        // Non-pointer fields are computed values -> .stack
                        const field_ref = state.refinements.at(field_gid);
                        if (field_ref.* == .pointer) {
                            paintSpatialMemory(state.refinements, field_gid, .{ .interned = state.ctx.meta });
                        } else {
                            paintSpatialMemory(state.refinements, field_gid, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
                        }
                    } else {
                        const src = params.elements[i];
                        copyMemorySafetyState(state, field_gid, src);
                    }
                }
            },
            else => {
                // Fallback: initialize to stack (computed value)
                paintSpatialMemory(state.refinements, result_gid, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
            },
        }
    }

    /// Copy memory_safety state from a source to a destination refinement.
    /// For interned/fnptr sources, destination is set to .interned (they are comptime values).
    fn copyMemorySafetyState(state: State, dst_gid: Gid, src: tag.Src) void {
        const src_gid: ?Gid = switch (src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => null, // Interned values - set .interned
            .fnptr => null, // Function pointers - set .interned
        };

        // For interned/fnptr sources, set .interned on destination
        if (src_gid == null) {
            interned_init(state.refinements, dst_gid);
            return;
        }

        // Copy analyte state recursively from source to destination
        copyMemorySafetyStateRecursive(state.refinements, dst_gid, src_gid.?, state.ctx);
    }

    /// Recursively copy memory_safety state from source GID to destination GID.
    /// If source doesn't have memory_safety, destination is left as null (no tracking).
    fn copyMemorySafetyStateRecursive(refinements: *Refinements, dst_gid: Gid, src_gid: Gid, ctx: *Context) void {
        const src_ref = refinements.at(src_gid);
        const dst_ref = refinements.at(dst_gid);

        // Copy memory_safety analyte based on type
        switch (dst_ref.*) {
            .scalar => |*s| {
                s.analyte.memory_safety = switch (src_ref.*) {
                    .scalar => |ss| ss.analyte.memory_safety,
                    else => null, // Type mismatch - leave untracked
                };
            },
            .pointer => |*p| {
                p.analyte.memory_safety = switch (src_ref.*) {
                    // The field gets all the targets of a pointer union afterwards, see tag.AggregateInit
                    inline .pointer, .pointer_union => |sp| sp.analyte.memory_safety,
                    else => null, // Type mismatch - leave untracked
                };
                // Aggregate initialization copies the pointer value, not the
                // pointee. tag.AggregateInit reconnects this pointer to the
                // source target after analysis dispatch. Initialize the
                // soon-to-be-orphaned type skeleton so testValid can still
                // inspect every entity in the table.
                paintSpatialMemory(refinements, p.info.to, .{ .stack = .{
                    .trace = ctx.captureTrace(),
                    .root_gid = null,
                } });
                initPointerTargetsPlaceholder(refinements, p.info.to);
            },
            .pointer_union => {},
            .optional => |*o| {
                o.analyte.memory_safety = switch (src_ref.*) {
                    .optional => |so| so.analyte.memory_safety,
                    else => null,
                };
                if (src_ref.* == .optional) {
                    copyMemorySafetyStateRecursive(refinements, o.to, src_ref.optional.to, ctx);
                }
            },
            .errorunion => |*e| {
                e.analyte.memory_safety = switch (src_ref.*) {
                    .errorunion => |se| se.analyte.memory_safety,
                    else => null,
                };
                if (src_ref.* == .errorunion) {
                    copyMemorySafetyStateRecursive(refinements, e.to, src_ref.errorunion.to, ctx);
                }
            },
            .@"struct" => |*s| {
                s.analyte.memory_safety = switch (src_ref.*) {
                    .@"struct" => |ss| ss.analyte.memory_safety,
                    else => null,
                };
                if (src_ref.* == .@"struct") {
                    const src_s = src_ref.@"struct";
                    for (s.fields, 0..) |field_gid, i| {
                        if (i < src_s.fields.len) {
                            copyMemorySafetyStateRecursive(refinements, field_gid, src_s.fields[i], ctx);
                        }
                        // Extra fields keep default null memory_safety
                    }
                }
                // If type mismatch, fields keep default null memory_safety
            },
            .@"union" => |*u| {
                u.analyte.memory_safety = switch (src_ref.*) {
                    .@"union" => |su| su.analyte.memory_safety,
                    else => null,
                };
                if (src_ref.* == .@"union") {
                    const src_u = src_ref.@"union";
                    for (u.fields, 0..) |maybe_field, i| {
                        const field_gid = maybe_field orelse continue;
                        if (i < src_u.fields.len) {
                            if (src_u.fields[i]) |src_field| {
                                copyMemorySafetyStateRecursive(refinements, field_gid, src_field, ctx);
                            }
                            // Else source field null - dest keeps default null memory_safety
                        }
                        // Extra fields keep default null memory_safety
                    }
                }
                // If type mismatch, fields keep default null memory_safety
            },
            .allocator => |*a| {
                a.analyte.memory_safety = switch (src_ref.*) {
                    .allocator => |sa| sa.analyte.memory_safety,
                    else => null,
                };
            },
            .hashmap => |*h| {
                h.analyte.memory_safety = switch (src_ref.*) {
                    .hashmap => |src_h| src_h.analyte.memory_safety,
                    else => null,
                };
                if (src_ref.* == .hashmap) {
                    copyMemorySafetyStateRecursive(refinements, h.metadata_gid, src_ref.hashmap.metadata_gid, ctx);
                }
            },
            .fnptr => |*f| {
                f.analyte.memory_safety = switch (src_ref.*) {
                    .fnptr => |sf| sf.analyte.memory_safety,
                    else => null,
                };
            },
            .recursive => |*rec| {
                rec.analyte.memory_safety = switch (src_ref.*) {
                    .recursive => |sr| sr.analyte.memory_safety,
                    else => null,
                };
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    pub fn wrap_errunion_err(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        const ref = state.refinements.at(ref_idx);
        if (ref.* != .errorunion) return;
        ref.errorunion.analyte.memory_safety = .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } };
        markPayloadErrorStub(state.refinements, ref.errorunion.to);
    }

    pub fn unwrap_errunion_err(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    pub fn unwrap_errunion_payload(state: State, index: usize, params: tag.UnwrapErrunionPayload) !void {
        _ = index;
        const src_gid: Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("unwrap_errunion_payload: source inst {d} has no refinement", .{inst}),
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse
                @panic("UnwrapErrunionPayload: interned constant not supported"),
            .fnptr => return,
        };

        const src_ref = state.refinements.at(src_gid);
        if (src_ref.* != .errorunion) {
            std.debug.panic("unwrap_errunion_payload: expected errorunion, got {s}", .{@tagName(src_ref.*)});
        }

        const payload_ref = state.refinements.at(src_ref.errorunion.to);
        const payload_ms = switch (payload_ref.*) {
            .void, .noreturn, .unimplemented => null,
            else => getAnalytePtrConst(payload_ref).memory_safety,
        } orelse return;
        if (payload_ms == .error_stub) {
            try Context.printTrace(state.ctx.captureTrace(), state.ctx.writer, "error union unwrap of error path in ", .{});
            return error.ErrorUnionUnwrap;
        }
    }

    pub fn preserve_early_return_payload(refinements: *Refinements, gid: Gid) bool {
        var visited = std.AutoHashMap(Gid, void).init(refinements.list.allocator);
        defer visited.deinit();
        return containsReachableAllocation(refinements, gid, &visited);
    }

    /// Whether a pointer target is only a stand-in: the payload slot of an error or
    /// null result, which no pointer on that path really refers to.
    pub fn target_absent(refinements: *Refinements, gid: Gid) bool {
        const ms = getMemorySafety(refinements.at(gid)) orelse return false;
        return ms == .placeholder or ms == .error_stub;
    }

    /// Whether an entity that is still allocated in one path was freed in the merged table.
    pub fn ended_on_other_path(merged: *Refinements, path: *Refinements, gid: Gid) bool {
        const merged_ms = getMemorySafety(merged.at(gid)) orelse return false;
        const path_ms = getMemorySafety(path.at(gid)) orelse return false;
        if (merged_ms != .allocated or path_ms != .allocated) return false;
        return merged_ms.allocated.freed != null and path_ms.allocated.freed == null;
    }

    fn containsReachableAllocation(refinements: *Refinements, gid: Gid, visited: *std.AutoHashMap(Gid, void)) bool {
        if (gid >= refinements.list.items.len) return false;
        if ((visited.getOrPut(gid) catch @panic("out of memory")).found_existing) return false; // values can refer to each other
        const ref = refinements.at(gid);
        if (ref.* == .pointer_union) {
            for (ref.pointer_union.members) |member| {
                if (containsReachableAllocation(refinements, member.to, visited)) return true;
            }
            return false;
        }
        const analyte = switch (ref.*) {
            .void, .noreturn, .unimplemented => return false,
            else => getAnalytePtrConst(ref),
        };
        if (analyte.memory_safety) |ms| {
            if (ms == .allocated) return true;
        }
        return switch (ref.*) {
            .pointer => |p| containsReachableAllocation(refinements, p.info.to, visited),
            .pointer_union => |p| blk: {
                for (p.members) |member| {
                    if (containsReachableAllocation(refinements, member.to, visited)) break :blk true;
                }
                break :blk false;
            },
            .optional => |o| containsReachableAllocation(refinements, o.to, visited),
            .errorunion => |e| containsReachableAllocation(refinements, e.to, visited),
            .recursive => |r| r.to != 0 and containsReachableAllocation(refinements, r.to, visited),
            .@"struct" => |s| blk: {
                for (s.fields) |field_gid| {
                    if (containsReachableAllocation(refinements, field_gid, visited)) break :blk true;
                }
                break :blk false;
            },
            .@"union" => |u| blk: {
                for (u.fields) |maybe_field_gid| {
                    const field_gid = maybe_field_gid orelse continue;
                    if (containsReachableAllocation(refinements, field_gid, visited)) break :blk true;
                }
                break :blk false;
            },
            .hashmap => |h| blk: {
                if (containsReachableAllocation(refinements, h.metadata_gid, visited)) break :blk true;
                for (h.entries) |entry| {
                    if (containsReachableAllocation(refinements, entry.key, visited) or
                        containsReachableAllocation(refinements, entry.value, visited)) break :blk true;
                }
                break :blk false;
            },
            .scalar, .allocator, .fnptr, .void, .noreturn, .unimplemented => false,
        };
    }

    pub fn slice(state: State, index: usize, params: anytype) !void {
        const ref_idx = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(ref_idx);
        if (result_ref.* == .pointer_union) {
            const source_gid: ?Gid = switch (params.ptr) {
                .inst => |inst| state.results[inst].refinement,
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
                .fnptr => null,
            };
            if (source_gid) |src_gid| {
                switch (state.refinements.at(src_gid).*) {
                    .pointer => |src| result_ref.pointer_union.analyte.memory_safety = src.analyte.memory_safety,
                    .pointer_union => |src| result_ref.pointer_union.analyte.memory_safety = src.analyte.memory_safety,
                    else => {},
                }
            }
            if (result_ref.pointer_union.analyte.memory_safety == null) {
                result_ref.pointer_union.analyte.memory_safety = .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } };
            }
            return;
        }
        if (result_ref.* == .pointer) {
            const source_gid: ?Gid = switch (params.ptr) {
                .inst => |inst| state.results[inst].refinement,
                .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
                .fnptr => null,
            };
            if (source_gid) |src_gid| {
                const src_ref = state.refinements.at(src_gid);
                if (src_ref.* == .pointer) {
                    result_ref.pointer.analyte.memory_safety = src_ref.pointer.analyte.memory_safety orelse .{ .stack = .{
                        .trace = state.ctx.captureTrace(),
                        .root_gid = null,
                    } };
                    initPointerTargetsPlaceholder(state.refinements, ref_idx);
                    return;
                }
            }
        }
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        // Initialize pointer targets to placeholder if not already set
        // (handles fallback case where typeToRefinement created fresh structure)
        initPointerTargetsPlaceholder(state.refinements, ref_idx);
    }

    pub fn dbg_inline_block(state: State, index: usize, params: anytype) !void {
        _ = params;
        setResultStack(state, index);
    }

    // =========================================================================
    // typeToRefinement initialization handlers
    // These set memory_safety on refinements created by typeToRefinement
    // =========================================================================

    /// The elements of a slice share one state if CLR can't tell them apart. A loop that uses each of them once frees
    /// the memory of another one in every run, so what belongs to an element is allocated again when the next run
    /// starts. It stays freed after the last run. Memory that the elements don't lead to isn't changed.
    pub fn next_element(before: *Refinements, refinements: *Refinements, slice_gid: Gid) !void {
        const allocator = refinements.list.allocator;
        var elements: std.ArrayListUnmanaged(Gid) = .empty; // and the parts of them
        defer elements.deinit(allocator);
        for (pointerInfos(before, slice_gid)) |info| {
            const target = before.at(info.to).*;
            if (target == .@"struct" and target.@"struct".is_array) return; // an array whose elements have their own state
            if (isFreedSince(before, refinements, info.to)) return; // the slice itself, so there is no other element
            try appendSpatial(before, info.to, &elements, allocator);
        }

        var freed: std.ArrayListUnmanaged(Gid) = .empty;
        defer freed.deinit(allocator);
        var visited = std.AutoHashMap(Gid, void).init(allocator);
        defer visited.deinit();
        var open: std.ArrayListUnmanaged(Gid) = .empty;
        defer open.deinit(allocator);
        try open.appendSlice(allocator, elements.items);
        while (open.pop()) |gid| {
            if ((try visited.getOrPut(gid)).found_existing) continue;
            for (pointerInfos(before, gid)) |info| {
                const first = open.items.len;
                try appendSpatial(before, info.to, &open, allocator);
                if (isFreedSince(before, refinements, info.to)) try freed.appendSlice(allocator, open.items[first..]);
            }
        }
        if (freed.items.len == 0) return;
        for ([_][]const Gid{ elements.items, freed.items }) |gids| {
            for (gids) |gid| try refinements.restoreEntity(before, gid);
        }
    }

    fn isFreedSince(before: *Refinements, refinements: *Refinements, gid: Gid) bool {
        const old = getMemorySafety(before.at(gid)) orelse return false; // isn't tracked
        const new = getMemorySafety(refinements.at(gid)) orelse return false; // isn't tracked
        return old == .allocated and old.allocated.freed == null and new == .allocated and new.allocated.freed != null;
    }

    /// Add a value and everything in it, but not what it points to.
    fn appendSpatial(refinements: *Refinements, gid: Gid, list: *std.ArrayListUnmanaged(Gid), allocator: std.mem.Allocator) !void {
        try list.append(allocator, gid);
        switch (refinements.at(gid).*) {
            .@"struct" => |s| for (s.fields) |field| try appendSpatial(refinements, field, list, allocator),
            .@"union" => |u| for (u.fields) |field| {
                try appendSpatial(refinements, field orelse continue, list, allocator); // isn't active
            },
            .optional => |o| try appendSpatial(refinements, o.to, list, allocator),
            .errorunion => |e| try appendSpatial(refinements, e.to, list, allocator),
            // A hash map manages its entries itself
            .scalar, .pointer, .pointer_union, .hashmap, .allocator, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// If the memory of a slice was freed and its length is then set to 0, like `ArrayList.clearAndFree` does, it
    /// doesn't hold the memory anymore. It becomes an empty constant slice, which can be freed again and grown.
    fn releaseEmptiedSlice(state: State, ptr: usize, src: tag.Src) !void {
        const refinements = state.refinements;
        const length = switch (src) {
            .inst => |inst| tag.splatKnownValue(refinements, state.results[inst].refinement orelse return), // has no value
            .interned => |interned| interned.value,
            .fnptr => null,
        };
        if (length != 0) return; // or it isn't known

        const ptr_tag = state.results[ptr].inst_tag orelse return; // not made by an instruction that is tracked
        if (ptr_tag != .ptr_slice_len_ptr or ptr_tag.ptr_slice_len_ptr.src != .inst) return; // another variable
        const pointer = refinements.at(state.results[ptr_tag.ptr_slice_len_ptr.src.inst].refinement.?);
        if (pointer.* != .pointer) return; // it isn't known which slice is emptied
        const slice_gid = pointer.pointer.info.to;

        var freed_gid: ?Gid = null;
        for (pointerInfos(refinements, slice_gid)) |info| {
            const ms = getMemorySafety(refinements.at(info.to)) orelse return; // not tracked
            switch (ms) {
                .allocated => |allocation| {
                    if (allocation.freed == null) return; // still has to be freed
                    freed_gid = info.to;
                },
                .interned, .error_stub => {}, // wasn't allocated on some path
                .stack, .placeholder => return,
            }
        }
        const old_gid = freed_gid orelse return; // nothing was freed

        // The elements keep their other states
        const empty_gid = try refinements.valueCopy(old_gid);
        paintSpatialMemory(refinements, empty_gid, .{ .interned = state.ctx.meta });
        const slot = refinements.at(slice_gid);
        const analyte = switch (slot.*) {
            .pointer => |p| p.analyte,
            .pointer_union => |p| blk: {
                refinements.list.allocator.free(p.members);
                break :blk p.analyte;
            },
            else => unreachable, // pointerInfos had none
        };
        slot.* = .{ .pointer = .{ .gid = slice_gid, .analyte = analyte, .info = .{ .to = empty_gid, .empty = true } } };
    }

    /// Set memory_safety on a refinement and its spatial children.
    /// Does NOT traverse pointer.to - pointees are separate memory locations.
    /// DOES traverse optional.to, errorunion.to, region.to, recursive.to - those are spatial.
    pub fn paintSpatialMemory(refinements: *Refinements, gid: Gid, ms: MemorySafety) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => {
                ref.scalar.analyte.memory_safety = ms;
            },
            .pointer => {
                ref.pointer.analyte.memory_safety = ms;
            },
            .pointer_union => |*p| {
                p.analyte.memory_safety = ms;
            },
            .optional => |o| {
                ref.optional.analyte.memory_safety = ms;
                paintSpatialMemory(refinements, o.to, ms);
            },
            .errorunion => |e| {
                ref.errorunion.analyte.memory_safety = ms;
                paintSpatialMemory(refinements, e.to, ms);
            },
            .@"struct" => |s| {
                ref.@"struct".analyte.memory_safety = ms;
                for (s.fields) |field_gid| {
                    paintSpatialMemory(refinements, field_gid, ms);
                }
            },
            .@"union" => |u| {
                ref.@"union".analyte.memory_safety = ms;
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        paintSpatialMemory(refinements, field_gid, ms);
                    }
                }
            },
            .allocator => |*a| a.analyte.memory_safety = ms,
            .hashmap => |*h| {
                h.analyte.memory_safety = ms;
                paintSpatialMemory(refinements, h.metadata_gid, ms);
            },
            .fnptr => |*f| f.analyte.memory_safety = ms,
            .recursive => |r| {
                ref.recursive.analyte.memory_safety = ms;
                if (r.to != 0) {
                    paintSpatialMemory(refinements, r.to, ms);
                }
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    fn initNullSpatialMemory(refinements: *Refinements, gid: Gid, ms: MemorySafety) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar => |*s| {
                if (s.analyte.memory_safety == null) s.analyte.memory_safety = ms;
            },
            .pointer => |*p| {
                if (p.analyte.memory_safety == null) p.analyte.memory_safety = ms;
            },
            .pointer_union => |*p| {
                if (p.analyte.memory_safety == null) p.analyte.memory_safety = ms;
            },
            .optional => |o| {
                if (ref.optional.analyte.memory_safety == null) ref.optional.analyte.memory_safety = ms;
                initNullSpatialMemory(refinements, o.to, ms);
            },
            .errorunion => |e| {
                if (ref.errorunion.analyte.memory_safety == null) ref.errorunion.analyte.memory_safety = ms;
                initNullSpatialMemory(refinements, e.to, ms);
            },
            .@"struct" => |s| {
                if (ref.@"struct".analyte.memory_safety == null) ref.@"struct".analyte.memory_safety = ms;
                for (s.fields) |field_gid| {
                    initNullSpatialMemory(refinements, field_gid, ms);
                }
            },
            .@"union" => |u| {
                if (ref.@"union".analyte.memory_safety == null) ref.@"union".analyte.memory_safety = ms;
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        initNullSpatialMemory(refinements, field_gid, ms);
                    }
                }
            },
            .allocator => |*a| {
                if (a.analyte.memory_safety == null) a.analyte.memory_safety = ms;
            },
            .hashmap => |*h| {
                if (h.analyte.memory_safety == null) h.analyte.memory_safety = ms;
            },
            .fnptr => |*f| {
                if (f.analyte.memory_safety == null) f.analyte.memory_safety = ms;
            },
            .recursive => |r| {
                if (ref.recursive.analyte.memory_safety == null) ref.recursive.analyte.memory_safety = ms;
                if (r.to != 0) {
                    initNullSpatialMemory(refinements, r.to, ms);
                }
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    /// What a constant points to is constant too, at every level. Marks those targets before `init`,
    /// which would take them for targets of unassigned pointers. `ty` is the type that the entity was
    /// created from.
    pub fn init_interned_targets(refinements: *Refinements, gid: Gid, ty: tag.Type) void {
        switch (ty) {
            .pointer => |pointer| {
                const target_gid = refinements.at(gid).pointer.info.to;
                paintSpatialMemory(refinements, target_gid, .{ .interned = comptime_interned_meta });
                init_interned_targets(refinements, target_gid, pointer.to.*);
            },
            .optional => |optional| init_interned_targets(refinements, refinements.at(gid).optional.to, optional.to.*),
            .@"struct" => |struct_type| for (refinements.at(gid).@"struct".fields, struct_type.fields) |field_gid, field_type| {
                init_interned_targets(refinements, field_gid, field_type);
            },
            .array => |array_type| for (refinements.at(gid).@"struct".fields) |field_gid| {
                init_interned_targets(refinements, field_gid, array_type.to.*);
            },
            // There is no payload or value that points to something
            .null, .undefined => {},
            // The type doesn't say whether the constant is an error, which has no payload. Only a
            // value can be known to be empty, so that shows that there is one.
            .errorunion => |errorunion| if (hasEmptySlice(errorunion.to.*)) {
                init_interned_targets(refinements, refinements.at(gid).errorunion.to, errorunion.to.*);
            },
            // A new union has no active field yet, and the others don't point to anything
            .@"union", .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .unimplemented => {},
        }
    }

    fn hasEmptySlice(ty: tag.Type) bool {
        return switch (ty) {
            .pointer => |pointer| pointer.empty,
            .optional => |optional| hasEmptySlice(optional.to.*),
            .errorunion => |errorunion| hasEmptySlice(errorunion.to.*),
            .@"struct" => |struct_type| for (struct_type.fields) |field_type| {
                if (hasEmptySlice(field_type)) break true;
            } else false,
            .array => |array_type| hasEmptySlice(array_type.to.*),
            .null, .undefined, .@"union", .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .unimplemented => false,
        };
    }

    /// A value that an exported function gets from C code, or finds in a global. What it points to belongs to
    /// that code, which can have allocated it.
    pub fn init_caller_value(refinements: *Refinements, gid: Gid, ctx: *Context) void {
        const allocator_gid = refinements.appendEntity(.{ .allocator = .{ .type_id = 0 } }) catch @panic("out of memory");
        tag.splatInitInterned(refinements, allocator_gid);
        initCallerTargets(refinements, gid, .{ .allocated = .{
            .trace = ctx.traceFromMeta(ctx.exported.?) catch @panic("out of memory"), // the caller only makes them for exported functions
            .root_gid = null,
            .from_caller = true,
            .allocator_gid = allocator_gid,
            .type_id = 0,
        } });
    }

    /// C code can have stored pointers where there were none. They refer to its own memory.
    pub fn written_by_c(refinements: *Refinements, gid: Gid, ctx: *Context) void {
        if (refinements.at(gid).* != .pointer) return;
        const ms = getMemorySafety(refinements.at(refinements.at(gid).pointer.info.to)) orelse return; // a type without memory
        if (ms == .placeholder) init_caller_value(refinements, gid, ctx);
    }

    fn initCallerTargets(refinements: *Refinements, gid: Gid, ms: MemorySafety) void {
        switch (refinements.at(gid).*) {
            .pointer => |p| {
                paintSpatialMemory(refinements, p.info.to, ms);
                initCallerTargets(refinements, p.info.to, ms);
            },
            .optional => |o| initCallerTargets(refinements, o.to, ms),
            .errorunion => |e| initCallerTargets(refinements, e.to, ms),
            .@"struct" => |s| for (s.fields) |field_gid| initCallerTargets(refinements, field_gid, ms),
            .@"union" => |u| for (u.fields) |maybe_field| {
                initCallerTargets(refinements, maybe_field orelse continue, ms); // inactive variant
            },
            .pointer_union => unreachable, // only merges make these, and the value is new
            .scalar, .allocator, .hashmap, .fnptr, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// Whether C code made this memory, and CLR only assumes what is in it.
    pub fn is_from_caller(refinements: *Refinements, gid: Gid) bool {
        return isFromCaller(refinements, gid);
    }

    /// Whether this is a constant, a global, or what a null C pointer points to.
    pub fn is_static(refinements: *Refinements, gid: Gid) bool {
        const ms = getMemorySafety(refinements.at(gid)) orelse return false; // isn't tracked
        return ms == .interned;
    }

    fn isFromCaller(refinements: *Refinements, gid: Gid) bool {
        const ms = getMemorySafety(refinements.at(gid)) orelse return false; // isn't tracked
        return ms == .allocated and ms.allocated.from_caller;
    }

    /// Whether nothing was assigned yet to the pointer that `gid` is the target of, so that no other
    /// pointer can refer to it.
    pub fn is_unassigned_target(refinements: *Refinements, gid: Gid) bool {
        // The target of a pointer that nothing was stored to has no state until its first store
        const ms = getMemorySafety(refinements.at(gid)) orelse return true;
        return ms == .placeholder;
    }

    /// Initialize unassigned pointer targets to .placeholder.
    /// Used after paintSpatialMemory when initializing refinements created by typeToRefinement.
    /// Pointers in the structure point to entities that don't have real values yet,
    /// so their targets get .placeholder memory_safety.
    /// IMPORTANT: Only paints if target doesn't already have memory_safety set.
    /// This prevents overwriting caller-owned entities when store aliases a pointer
    /// to point at an existing entity with valid memory_safety.
    /// Values can refer to each other, so each pointer is followed once. Following it again would change nothing.
    pub fn initPointerTargetsPlaceholder(refinements: *Refinements, gid: Gid) void {
        var followed: std.AutoHashMapUnmanaged(Gid, void) = .empty;
        defer followed.deinit(refinements.list.allocator);
        initPointerTargetsPlaceholderInner(refinements, gid, &followed);
    }

    fn initPointerTargetsPlaceholderInner(refinements: *Refinements, gid: Gid, followed: *std.AutoHashMapUnmanaged(Gid, void)) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .scalar, .allocator, .hashmap, .fnptr, .void, .noreturn, .unimplemented => {},
            .pointer => |p| {
                if ((followed.getOrPut(refinements.list.allocator, gid) catch @panic("out of memory")).found_existing) return;
                // Only set target to placeholder if it doesn't already have memory_safety set
                // This prevents overwriting caller-owned entities that were aliased via store
                const target_ref = refinements.at(p.info.to);
                if (getMemorySafety(target_ref)) |target_ms| {
                    initNullSpatialMemory(refinements, p.info.to, target_ms);
                } else {
                    paintSpatialMemory(refinements, p.info.to, .{ .placeholder = {} });
                }
                initPointerTargetsPlaceholderInner(refinements, p.info.to, followed);
            },
            .pointer_union => |p| {
                if ((followed.getOrPut(refinements.list.allocator, gid) catch @panic("out of memory")).found_existing) return;
                for (p.members) |member| {
                    initPointerTargetsPlaceholderInner(refinements, member.to, followed);
                }
            },
            .optional => |o| initPointerTargetsPlaceholderInner(refinements, o.to, followed),
            .errorunion => |e| initPointerTargetsPlaceholderInner(refinements, e.to, followed),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    initPointerTargetsPlaceholderInner(refinements, field_gid, followed);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        initPointerTargetsPlaceholderInner(refinements, field_gid, followed);
                    }
                }
            },
            .recursive => |r| {
                if ((followed.getOrPut(refinements.list.allocator, gid) catch @panic("out of memory")).found_existing) return;
                if (r.to != 0) {
                    initPointerTargetsPlaceholderInner(refinements, r.to, followed);
                }
            },
        }
    }

    /// Copy memory_safety from source refinement to destination refinement recursively.
    /// Used when storing a struct value to copy the source's field memory_safety to the destination.
    /// Unlike paintSpatialMemory which sets a uniform value, this copies from corresponding source fields.
    pub fn copyMemorySafetyRecursive(refinements: *Refinements, dest_gid: Gid, src_gid: Gid) void {
        var followed: Refinements.Followed = .{ .allocator = refinements.list.allocator };
        defer followed.deinit();
        copyMemorySafetyRecursiveOnce(refinements, dest_gid, src_gid, &followed);
    }

    fn copyMemorySafetyRecursiveOnce(refinements: *Refinements, dest_gid: Gid, src_gid: Gid, followed: *Refinements.Followed) void {
        const dest_ref = refinements.at(dest_gid);
        const src_ref = refinements.at(src_gid);

        switch (dest_ref.*) {
            .scalar => {
                if (src_ref.* == .scalar) {
                    if (src_ref.scalar.analyte.memory_safety) |ms| {
                        dest_ref.scalar.analyte.memory_safety = ms;
                    }
                }
            },
            .pointer => {
                if (src_ref.* == .pointer) {
                    if (src_ref.pointer.analyte.memory_safety) |ms| {
                        dest_ref.pointer.analyte.memory_safety = ms;
                    }
                    // Also copy pointee state (added for struct stores)
                    if (followed.isFirstPair(dest_ref.pointer.info.to, src_ref.pointer.info.to)) copyMemorySafetyRecursiveOnce(refinements, dest_ref.pointer.info.to, src_ref.pointer.info.to, followed);
                }
            },
            .pointer_union => {},
            .optional => |dest_o| {
                if (src_ref.* == .optional) {
                    const src_o = src_ref.optional;
                    if (src_o.analyte.memory_safety) |ms| {
                        dest_ref.optional.analyte.memory_safety = ms;
                    }
                    copyMemorySafetyRecursiveOnce(refinements, dest_o.to, src_o.to, followed);
                }
            },
            .errorunion => |dest_e| {
                if (src_ref.* == .errorunion) {
                    const src_e = src_ref.errorunion;
                    if (src_e.analyte.memory_safety) |ms| {
                        dest_ref.errorunion.analyte.memory_safety = ms;
                    }
                    copyMemorySafetyRecursiveOnce(refinements, dest_e.to, src_e.to, followed);
                }
            },
            .@"struct" => |dest_s| {
                if (src_ref.* == .@"struct") {
                    const src_s = src_ref.@"struct";
                    if (src_s.analyte.memory_safety) |ms| {
                        dest_ref.@"struct".analyte.memory_safety = ms;
                    }
                    for (dest_s.fields, src_s.fields) |dest_field_gid, src_field_gid| {
                        copyMemorySafetyRecursiveOnce(refinements, dest_field_gid, src_field_gid, followed);
                    }
                }
            },
            .@"union" => |dest_u| {
                if (src_ref.* == .@"union") {
                    const src_u = src_ref.@"union";
                    if (src_u.analyte.memory_safety) |ms| {
                        dest_ref.@"union".analyte.memory_safety = ms;
                    }
                    for (dest_u.fields, src_u.fields) |maybe_dest_gid, maybe_src_gid| {
                        if (maybe_dest_gid) |dest_field_gid| {
                            if (maybe_src_gid) |src_field_gid| {
                                copyMemorySafetyRecursiveOnce(refinements, dest_field_gid, src_field_gid, followed);
                            }
                        }
                    }
                }
            },
            .allocator => {
                if (src_ref.* == .allocator) {
                    if (src_ref.allocator.analyte.memory_safety) |ms| {
                        dest_ref.allocator.analyte.memory_safety = ms;
                    }
                }
            },
            .hashmap => {
                if (src_ref.* == .hashmap) {
                    dest_ref.hashmap.analyte.memory_safety = src_ref.hashmap.analyte.memory_safety;
                }
            },
            .fnptr => {
                if (src_ref.* == .fnptr) {
                    if (src_ref.fnptr.analyte.memory_safety) |ms| {
                        dest_ref.fnptr.analyte.memory_safety = ms;
                    }
                }
            },
            .recursive => |dest_r| {
                if (src_ref.* == .recursive) {
                    const src_r = src_ref.recursive;
                    if (src_r.analyte.memory_safety) |ms| {
                        dest_ref.recursive.analyte.memory_safety = ms;
                    }
                    if (dest_r.to != 0 and src_r.to != 0) {
                        copyMemorySafetyRecursiveOnce(refinements, dest_r.to, src_r.to, followed);
                    }
                }
            },
            .void, .noreturn, .unimplemented => {},
        }
    }

    /// Block creates result via typeToRefinement - initialize memory_safety
    pub fn block(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        initPointerTargetsPlaceholder(state.refinements, ref_idx);
    }

    /// MkAllocator creates an allocator refinement - initialize memory_safety
    pub fn mkallocator(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        const ref = state.refinements.at(ref_idx);
        ref.allocator.analyte.memory_safety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };
    }

    /// StructFieldVal may create refinement via typeToRefinement for interned/global
    /// structs or for inactive union fields - initialize memory_safety
    pub fn struct_field_val(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        // Only init if memory_safety is null (not already set by container)
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        initPointerTargetsPlaceholder(state.refinements, ref_idx);
    }

    /// UnionInit creates union entity and may create field via typeToRefinement
    pub fn union_init(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        initPointerTargetsPlaceholder(state.refinements, ref_idx);
    }

    /// Bitcast may create optional wrapper - initialize memory_safety
    pub fn bitcast(state: State, index: usize, params: tag.Bitcast) !void {
        const ref_idx = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(ref_idx);
        const src_gid: ?Gid = switch (params.src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        if (src_gid) |source_gid| {
            const src_ref = state.refinements.at(source_gid);
            if (src_ref.* == .pointer) {
                const pointer_ms: MemorySafety = src_ref.pointer.analyte.memory_safety orelse .{ .stack = .{
                    .trace = state.ctx.captureTrace(),
                    .root_gid = null,
                } };
                switch (result_ref.*) {
                    .pointer => {
                        result_ref.pointer.analyte.memory_safety = pointer_ms;
                        initPointerTargetsPlaceholder(state.refinements, ref_idx);
                        return;
                    },
                    .optional => |opt| {
                        result_ref.optional.analyte.memory_safety = .{ .stack = .{
                            .trace = state.ctx.captureTrace(),
                            .root_gid = null,
                        } };
                        const payload_ref = state.refinements.at(opt.to);
                        if (payload_ref.* == .pointer) {
                            payload_ref.pointer.analyte.memory_safety = pointer_ms;
                            initPointerTargetsPlaceholder(state.refinements, ref_idx);
                            return;
                        }
                    },
                    else => {},
                }
            }
        }
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        initPointerTargetsPlaceholder(state.refinements, ref_idx);
    }

    /// SetUnionTag creates new field entity via typeToRefinement
    pub fn set_union_tag(state: State, index: usize, params: tag.SetUnionTag) !void {
        _ = index;
        const field_index = params.field_index orelse return;
        const ptr_gid: Gid = switch (params.ptr) {
            .inst => |inst| state.results[inst].refinement orelse return,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return,
        };
        const union_gid = state.refinements.at(ptr_gid).pointer.info.to;
        const field_gid = state.refinements.at(union_gid).@"union".fields[field_index] orelse return;
        paintSpatialMemory(state.refinements, field_gid, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
        initPointerTargetsPlaceholder(state.refinements, field_gid);
    }

    /// WrapErrunionPayload may create payload via typeToRefinement
    pub fn wrap_errunion_payload(state: State, index: usize, params: anytype) !void {
        const result_gid = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .errorunion) return;

        const payload_gid = result_ref.errorunion.to;
        const payload_ref = state.refinements.at(payload_gid);
        const payload_ms = switch (payload_ref.*) {
            .scalar => |s| s.analyte.memory_safety,
            .pointer => |p| p.analyte.memory_safety,
            .pointer_union => |p| p.analyte.memory_safety,
            .optional => |o| o.analyte.memory_safety,
            .errorunion => |e| e.analyte.memory_safety,
            .@"struct" => |s| s.analyte.memory_safety,
            .@"union" => |u| u.analyte.memory_safety,
            .allocator => |a| a.analyte.memory_safety,
            .hashmap => |h| h.analyte.memory_safety,
            .fnptr => |f| f.analyte.memory_safety,
            .recursive => |r| r.analyte.memory_safety,
            .void, .noreturn, .unimplemented => null,
        } orelse std.debug.panic("wrap_errunion_payload: payload has no memory_safety", .{});

        // The errorunion WRAPPER is a new computed value on the stack (or interned if from comptime).
        // The PAYLOAD can be anything - stack, allocated, or interned - it retains its own memory_safety.
        // For example, toOwnedSlice returns errorunion!([]u8) where the payload is an allocated slice.
        _ = payload_ms; // Payload's memory_safety is preserved, not overwritten
        const paint: MemorySafety = switch (params.src) {
            .interned, .fnptr => .{ .interned = comptime_interned_meta },
            .inst => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } },
        };

        result_ref.errorunion.analyte.memory_safety = paint;
    }

    /// WrapOptional creates an optional refinement - initialize memory_safety
    pub fn wrap_optional(state: State, index: usize, params: anytype) !void {
        const result_gid = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .optional) return;

        const payload_gid = result_ref.optional.to;
        const payload_ref = state.refinements.at(payload_gid);
        const payload_ms = switch (payload_ref.*) {
            .scalar => |s| s.analyte.memory_safety,
            .pointer => |p| p.analyte.memory_safety,
            .pointer_union => |p| p.analyte.memory_safety,
            .optional => |o| o.analyte.memory_safety,
            .errorunion => |e| e.analyte.memory_safety,
            .@"struct" => |s| s.analyte.memory_safety,
            .@"union" => |u| u.analyte.memory_safety,
            .allocator => |a| a.analyte.memory_safety,
            .hashmap => |h| h.analyte.memory_safety,
            .fnptr => |f| f.analyte.memory_safety,
            .recursive => |r| r.analyte.memory_safety,
            .void, .noreturn, .unimplemented => null,
        } orelse std.debug.panic("wrap_optional: payload has no memory_safety", .{});

        // The optional WRAPPER is a new computed value on the stack (or interned if from comptime).
        // The PAYLOAD can be anything - stack, allocated, or interned - it retains its own memory_safety.
        // For example, an optional containing a pointer to allocated memory.
        _ = payload_ms; // Payload's memory_safety is preserved, not overwritten
        const paint: MemorySafety = switch (params.src) {
            .interned, .fnptr => .{ .interned = comptime_interned_meta },
            .inst => .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } },
        };

        result_ref.optional.analyte.memory_safety = paint;
    }

    pub fn hashmap_header(state: State, index: usize, params: tag.HashMapHeader) !void {
        const result_gid = state.results[index].refinement orelse
            std.debug.panic("hashmap_header: result instruction {d} has no refinement", .{index});
        try paintHashMapPointerView(state, result_gid, params.self);
    }

    fn handleHashMapPointerAccessor(state: State, index: usize, args: []const tag.Src) !void {
        if (args.len < 1) return;
        const result_gid = state.results[index].refinement orelse return;
        try paintHashMapPointerView(state, result_gid, args[0]);
    }

    fn handleHashMapValueIterator(state: State, index: usize, args: []const tag.Src) !void {
        if (args.len < 1) return;
        const result_gid = state.results[index].refinement orelse return;
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .@"struct" or result_ref.@"struct".fields.len != 3) {
            std.debug.panic("hashmap valueIterator: expected three-field iterator struct", .{});
        }
        // The field list is allocated separately, so it survives table growth.
        const fields = result_ref.@"struct".fields;

        if (getHashMapGid(state, args[0])) |map_gid| {
            const map_ref = state.refinements.at(map_gid);
            if (map_ref.* == .hashmap) {
                paintPrivilegedHashMapView(state, fields[1], map_gid, map_ref.hashmap.metadata_gid);
                if (try composeHashMapEntries(state, map_gid, .value)) |values_gid| {
                    paintPrivilegedHashMapView(state, fields[2], map_gid, values_gid);
                }
                return;
            }
        }

        try paintHashMapPointerView(state, fields[1], args[0]);
        try paintHashMapPointerView(state, fields[2], args[0]);
    }

    fn handleHashMapIterator(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap iterator missing self");
        const map_gid = getHashMapGid(state, args[0]) orelse @panic("hashmap iterator self is not privileged hashmap");
        const result_gid = requireResult(state, index, "hashmap iterator");
        const result = state.refinements.at(result_gid);
        if (result.* != .@"struct" or result.@"struct".fields.len != 2) {
            @panic("hashmap iterator: expected two-field iterator struct");
        }
        paintPrivilegedHashMapView(state, result.@"struct".fields[0], map_gid, map_gid);
        paintSpatialMemory(state.refinements, result.@"struct".fields[1], .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } });
    }

    fn handleHashMapIteratorNext(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap Iterator.next missing self");
        const self_gid = srcGid(state, args[0]) orelse @panic("hashmap Iterator.next self has no refinement");
        const self_ref = state.refinements.at(self_gid);
        const iterator_gid = if (self_ref.* == .pointer) self_ref.pointer.info.to else self_gid;
        const iterator = state.refinements.at(iterator_gid);
        if (iterator.* != .@"struct" or iterator.@"struct".fields.len != 2) {
            @panic("hashmap Iterator.next self is not iterator struct");
        }
        const map_pointer = state.refinements.at(iterator.@"struct".fields[0]);
        if (map_pointer.* != .pointer) @panic("hashmap Iterator.next map field is not pointer");
        const map_gid = map_pointer.pointer.info.to;
        const map = state.refinements.at(map_gid);
        if (map.* != .hashmap) @panic("hashmap Iterator.next map field does not target privileged hashmap");

        const result_gid = requireResult(state, index, "hashmap Iterator.next");
        const result = state.refinements.at(result_gid);
        if (result.* != .optional) @panic("hashmap Iterator.next result is not optional");
        const entry = state.refinements.at(result.optional.to);
        if (entry.* != .@"struct" or entry.@"struct".fields.len != 2) {
            @panic("hashmap Iterator.next payload is not a two-field entry struct");
        }
        // Composing entries can reallocate the table and invalidate the entry pointer.
        const entry_fields = entry.@"struct".fields;
        const entries_yielded = iterator.@"struct".iteration != .not_started;
        iterator.@"struct".iteration = if (entries_yielded) .repeated else .{ .first = result_gid };

        var stand_ins = std.AutoHashMap(Gid, Gid).init(state.ctx.allocator);
        defer stand_ins.deinit();
        if (composeHashMapEntries(state, map_gid, .key) catch @panic("out of memory")) |keys_gid| {
            if (entries_yielded) replaceFreedTargets(state.refinements, keys_gid, &stand_ins) catch @panic("out of memory");
            paintPrivilegedHashMapView(state, entry_fields[0], map_gid, keys_gid);
        }
        if (composeHashMapEntries(state, map_gid, .value) catch @panic("out of memory")) |values_gid| {
            if (entries_yielded) replaceFreedTargets(state.refinements, values_gid, &stand_ins) catch @panic("out of memory");
            paintPrivilegedHashMapView(state, entry_fields[1], map_gid, values_gid);
        }
    }

    /// Make a value yielded by a HashMap iterator stand for an entry that was not
    /// yielded before. An iterator visits each entry once, so memory the loop already
    /// freed belongs to an earlier entry: point the value at an unfreed copy instead.
    /// Targets that were not freed stay shared, so leaks are still found on them.
    fn replaceFreedTargets(refinements: *Refinements, value_gid: Gid, stand_ins: *std.AutoHashMap(Gid, Gid)) error{OutOfMemory}!void {
        switch (refinements.at(value_gid).*) {
            .pointer => |p| {
                const target = try unfreedTarget(refinements, p.info.to, stand_ins);
                refinements.at(value_gid).pointer.info.to = target;
            },
            .pointer_union => |p| {
                // The member slice is allocated separately, so it survives table growth.
                for (p.members, 0..) |*member, i| {
                    // Two entries holding the same pointer really do yield it twice.
                    const shared = for (p.members, 0..) |other, j| {
                        if (i != j and other.to == member.to) break true;
                    } else false;
                    if (!shared) member.to = try unfreedTarget(refinements, member.to, stand_ins);
                }
            },
            .optional => |o| try replaceFreedTargets(refinements, o.to, stand_ins),
            .errorunion => |e| try replaceFreedTargets(refinements, e.to, stand_ins),
            .@"struct" => |s| for (s.fields) |field_gid| try replaceFreedTargets(refinements, field_gid, stand_ins),
            .@"union" => |u| for (u.fields) |maybe_field| {
                const field_gid = maybe_field orelse continue; // inactive variant
                try replaceFreedTargets(refinements, field_gid, stand_ins);
            },
            .scalar, .allocator, .fnptr, .hashmap, .recursive, .void, .noreturn, .unimplemented => {},
        }
    }

    /// The target itself, or an unfreed copy of it when it was freed.
    fn unfreedTarget(refinements: *Refinements, target_gid: Gid, stand_ins: *std.AutoHashMap(Gid, Gid)) error{OutOfMemory}!Gid {
        if (stand_ins.get(target_gid)) |copy_gid| return copy_gid;
        const ms = getMemorySafety(refinements.at(target_gid)) orelse return target_gid;
        if (ms != .allocated or ms.allocated.freed == null) return target_gid;

        const copy_gid = try refinements.valueCopy(target_gid);
        // Recorded before following pointers, which may lead back here.
        try stand_ins.put(target_gid, copy_gid);
        clearFreedRecursive(refinements, copy_gid);
        try replaceFreedTargets(refinements, copy_gid, stand_ins);
        return copy_gid;
    }

    /// Counterpart of setFreedRecursive.
    fn clearFreedRecursive(refinements: *Refinements, gid: Gid) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .void, .noreturn, .unimplemented => return,
            else => {},
        }
        if (getAnalytePtr(ref).memory_safety) |*ms| {
            if (ms.* == .allocated) ms.allocated.freed = null;
        }
        switch (ref.*) {
            .@"struct" => |s| for (s.fields) |field_gid| clearFreedRecursive(refinements, field_gid),
            .@"union" => |u| for (u.fields) |maybe_field| {
                const field_gid = maybe_field orelse continue; // inactive variant
                clearFreedRecursive(refinements, field_gid);
            },
            .optional => |o| clearFreedRecursive(refinements, o.to),
            .errorunion => |e| clearFreedRecursive(refinements, e.to),
            else => {},
        }
    }

    fn paintPrivilegedHashMapView(state: State, result_gid: Gid, map_gid: Gid, target_gid: Gid) void {
        const result = state.refinements.at(result_gid);
        if (result.* != .pointer) @panic("privileged hashmap view result is not pointer");
        const map_ms = state.refinements.at(map_gid).hashmap.analyte.memory_safety orelse
            @panic("privileged hashmap view has no storage provenance");
        result.pointer.info.to = target_gid;
        result.pointer.analyte.memory_safety = switch (map_ms) {
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .root_gid = state.refinements.at(map_gid).hashmap.metadata_gid,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
            } },
            else => map_ms,
        };
    }

    fn handleHashMapFieldIteratorNext(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap FieldIterator.next missing self");
        const self_gid = srcGid(state, args[0]) orelse @panic("hashmap FieldIterator.next self has no refinement");
        const self_ref = state.refinements.at(self_gid);
        const iterator_gid = if (self_ref.* == .pointer) self_ref.pointer.info.to else self_gid;
        const iterator = state.refinements.at(iterator_gid);
        if (iterator.* != .@"struct" or iterator.@"struct".fields.len != 3) {
            @panic("hashmap FieldIterator.next self is not iterator struct");
        }
        const values_field = state.refinements.at(iterator.@"struct".fields[2]);
        if (values_field.* != .pointer) @panic("hashmap FieldIterator.next values field is not pointer");
        const values_pointer = values_field.pointer;
        const result_gid = requireResult(state, index, "hashmap FieldIterator.next");
        const entries_yielded = iterator.@"struct".iteration != .not_started;
        iterator.@"struct".iteration = if (entries_yielded) .repeated else .{ .first = result_gid };

        // Growing the table invalidates pointers into it, so do this before taking more.
        var values_gid = values_pointer.info.to;
        if (entries_yielded) {
            var stand_ins = std.AutoHashMap(Gid, Gid).init(state.ctx.allocator);
            defer stand_ins.deinit();
            const copy_gid = state.refinements.valueCopy(values_gid) catch @panic("out of memory");
            replaceFreedTargets(state.refinements, copy_gid, &stand_ins) catch @panic("out of memory");
            // Without freed targets the original slot still describes the entries.
            if (stand_ins.count() > 0) values_gid = copy_gid;
        }

        const result = state.refinements.at(result_gid);
        if (result.* != .optional) @panic("hashmap FieldIterator.next result is not optional");
        const result_pointer = state.refinements.at(result.optional.to);
        if (result_pointer.* != .pointer) @panic("hashmap FieldIterator.next payload is not pointer");
        result_pointer.pointer.info.to = values_gid;
        result_pointer.pointer.analyte.memory_safety = values_pointer.analyte.memory_safety;
    }

    fn handleHashMapDeallocate(state: State, args: []const tag.Src) void {
        if (args.len < 1) return;
        const metadata_ptr_gid = getHashMapMetadataPointerGid(state, args[0]);
        const metadata_ptr_ref = state.refinements.at(metadata_ptr_gid);
        if (metadata_ptr_ref.* != .pointer) {
            std.debug.panic("hashmap_deallocate: expected metadata payload pointer, got {s}", .{@tagName(metadata_ptr_ref.*)});
        }

        const metadata_region_gid = metadata_ptr_ref.pointer.info.to;
        const region_ref = state.refinements.at(metadata_region_gid);
        const analyte = getAnalytePtr(region_ref);
        const ms = analyte.memory_safety orelse return;
        if (ms != .allocated) return;
        var allocation = ms.allocated;
        if (allocation.freed == null) {
            allocation.freed = .{ .trace = state.ctx.captureTrace() };
        }
        setFreedForEquivalentAllocations(state.refinements, allocation);
    }

    fn setFreedForEquivalentAllocations(refinements: *Refinements, allocation: Allocated) void {
        for (refinements.list.items) |*ref| {
            switch (ref.*) {
                .void, .noreturn, .unimplemented => continue,
                else => {},
            }
            const analyte = getAnalytePtr(ref);
            const candidate = analyte.memory_safety orelse continue;
            if (candidate != .allocated) continue;
            if (!sameAllocationMetadata(candidate.allocated, allocation)) continue;
            analyte.memory_safety = .{ .allocated = allocation };
        }
    }

    fn paintHashMapPointerView(state: State, result_gid: Gid, self: tag.Src) !void {
        const result_ref = state.refinements.at(result_gid);
        if (result_ref.* != .pointer) {
            std.debug.panic("hashmap_header: expected pointer result, got {s}", .{@tagName(result_ref.*)});
        }

        const metadata_ptr_gid = getHashMapMetadataPointerGid(state, self);
        const metadata_ptr_ref = state.refinements.at(metadata_ptr_gid);
        if (metadata_ptr_ref.* != .pointer) {
            std.debug.panic("hashmap_header: expected metadata payload pointer, got {s}", .{@tagName(metadata_ptr_ref.*)});
        }

        const raw_pointer_ms = metadata_ptr_ref.pointer.analyte.memory_safety orelse
            std.debug.panic("hashmap_header: metadata pointer has no memory_safety", .{});
        const pointer_ms = switch (raw_pointer_ms) {
            .placeholder, .error_stub => return error.HashMapStorageProvenanceMissing,
            else => raw_pointer_ms,
        };
        result_ref.pointer.analyte.memory_safety = pointer_ms;

        const raw_pointee_ms = getMemorySafety(state.refinements.at(metadata_ptr_ref.pointer.info.to)) orelse pointer_ms;
        const pointee_ms = switch (raw_pointee_ms) {
            .placeholder, .error_stub => return error.HashMapStorageProvenanceMissing,
            else => raw_pointee_ms,
        };
        paintSpatialMemory(state.refinements, result_ref.pointer.info.to, pointee_ms);
        initPointerTargetsPlaceholder(state.refinements, result_ref.pointer.info.to);
    }

    fn handleHashMapManagedPut(state: State, args: []const tag.Src) !void {
        if (args.len < 1) return;
        const managed_gid = getHashMapGid(state, args[0]) orelse return;
        const managed = state.refinements.at(managed_gid);
        if (managed.* == .hashmap) {
            if (args.len < 3) @panic("hashmap put missing key or value");

            const key_gid = try hashMapEntryGid(state, args[1]) orelse return;
            const value_gid = try hashMapEntryGid(state, args[2]) orelse return;
            try appendHashMapEntry(state.refinements, managed_gid, .{ .key = key_gid, .value = value_gid });
            const map = state.refinements.at(managed_gid).hashmap;
            const allocator_gid = map.allocator_gid orelse
                @panic("hashmap put before allocator initialization");
            const metadata_gid = map.metadata_gid;
            if (state.refinements.at(metadata_gid).* != .scalar) {
                @panic("hashmap metadata slot is not scalar");
            }
            const allocation: MemorySafety = .{ .allocated = .{
                .trace = state.ctx.captureTrace(),
                .root_gid = metadata_gid,
                .allocator_gid = allocator_gid,
                .type_id = state.refinements.at(allocator_gid).allocator.type_id,
            } };
            state.refinements.at(metadata_gid).scalar.analyte.memory_safety = allocation;
            state.refinements.at(managed_gid).hashmap.analyte.memory_safety = allocation;
            return;
        }

        if (managed.* != .@"struct" or managed.@"struct".fields.len < 2) return;
        const unmanaged_gid = managed.@"struct".fields[0];
        const allocator_gid = managed.@"struct".fields[1];
        if (state.refinements.at(allocator_gid).* != .allocator) return;
        const unmanaged = state.refinements.at(unmanaged_gid);
        if (unmanaged.* != .@"struct" or unmanaged.@"struct".fields.len == 0) return;
        const metadata = state.refinements.at(unmanaged.@"struct".fields[0]);
        if (metadata.* != .optional) return;
        const metadata_ptr = state.refinements.at(metadata.optional.to);
        if (metadata_ptr.* != .pointer) return;

        const region_gid = metadata_ptr.pointer.info.to;
        const existing = getAnalytePtr(state.refinements.at(region_gid)).memory_safety;
        if (existing != null and existing.? == .allocated) return;

        const allocation: MemorySafety = .{ .allocated = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = region_gid,
            .allocator_gid = allocator_gid,
            .type_id = state.refinements.at(allocator_gid).allocator.type_id,
        } };
        metadata_ptr.pointer.analyte.memory_safety = allocation;
        paintSpatialMemory(state.refinements, region_gid, allocation);
    }

    const HashMapEntryField = enum { key, value };

    fn hashMapEntryGid(state: State, src: tag.Src) !?Gid {
        if (srcGid(state, src)) |gid| return gid;
        return switch (src) {
            .interned => |interned| blk: {
                const gid = try state.refinements.appendEntity(try tag.typeToRefinement(interned.ty, state.refinements));
                tag.splatInitInternedValue(state.refinements, gid, interned.ty);
                break :blk gid;
            },
            .fnptr => null,
            .inst => unreachable,
        };
    }

    fn appendHashMapEntry(refinements: *Refinements, map_gid: Gid, entry: Refinements.Refinement.HashMapRef.Entry) !void {
        const allocator = refinements.list.allocator;
        const map = refinements.at(map_gid);
        if (map.* != .hashmap) @panic("appendHashMapEntry target is not hashmap");
        const old_entries = map.hashmap.entries;
        const entries = try allocator.realloc(old_entries, old_entries.len + 1);
        entries[old_entries.len] = entry;
        refinements.at(map_gid).hashmap.entries = entries;
    }

    fn composeHashMapEntries(state: State, map_gid: Gid, comptime field: HashMapEntryField) !?Gid {
        const map = state.refinements.at(map_gid);
        if (map.* != .hashmap) @panic("composeHashMapEntries target is not hashmap");
        // valueCopy can grow the refinement table, so preserve the separately
        // allocated entry slice before creating the composed view.
        const entries = map.hashmap.entries;
        if (entries.len == 0) return null;

        const first = switch (field) {
            .key => entries[0].key,
            .value => entries[0].value,
        };
        const slot_gid = try state.refinements.valueCopy(first);
        for (entries[1..]) |entry| {
            const source_gid = switch (field) {
                .key => entry.key,
                .value => entry.value,
            };
            installHashMapSlot(state.refinements, slot_gid, source_gid);
        }
        state.refinements.at(slot_gid).setMultiplicity(.region);
        return slot_gid;
    }

    fn installHashMapInternedSlot(state: State, slot_gid: Gid, interned: core.Interned) !void {
        const refinement = try tag.typeToRefinement(interned.ty, state.refinements);
        state.refinements.at(slot_gid).* = refinement;
        switch (state.refinements.at(slot_gid).*) {
            .void, .noreturn, .unimplemented => {},
            inline else => |*data| data.gid = slot_gid,
        }
        tag.splatInitInternedValue(state.refinements, slot_gid, interned.ty);
    }

    fn installHashMapSlot(refinements: *Refinements, slot_gid: Gid, source_gid: Gid) void {
        const slot = refinements.at(slot_gid);
        const source = refinements.at(source_gid);

        const existing_member_count: usize = switch (slot.*) {
            .pointer => 1,
            .pointer_union => |pointer_union| pointer_union.members.len,
            else => 0,
        };
        const source_member_count: usize = switch (source.*) {
            .pointer => 1,
            .pointer_union => |pointer_union| pointer_union.members.len,
            else => 0,
        };

        if (existing_member_count > 0 and source_member_count > 0) {
            const allocator = refinements.list.allocator;
            const analyte = switch (slot.*) {
                .pointer => |pointer| pointer.analyte.copy(allocator) catch @panic("out of memory"),
                .pointer_union => |pointer_union| pointer_union.analyte.copy(allocator) catch @panic("out of memory"),
                else => unreachable,
            };
            errdefer analyte.deinit(allocator);

            const members = allocator.alloc(Refinements.Refinement.PointerInfo, existing_member_count + source_member_count) catch @panic("out of memory");
            errdefer allocator.free(members);
            var member_index: usize = 0;
            switch (slot.*) {
                .pointer => |pointer| {
                    members[member_index] = pointer.info;
                    member_index += 1;
                },
                .pointer_union => |pointer_union| {
                    @memcpy(members[0..pointer_union.members.len], pointer_union.members);
                    member_index = pointer_union.members.len;
                },
                else => unreachable,
            }
            switch (source.*) {
                .pointer => |pointer| members[member_index] = pointer.info,
                .pointer_union => |pointer_union| @memcpy(members[member_index..], pointer_union.members),
                else => unreachable,
            }

            switch (slot.*) {
                .pointer => |pointer| pointer.analyte.deinit(allocator),
                .pointer_union => |pointer_union| {
                    pointer_union.analyte.deinit(allocator);
                    allocator.free(pointer_union.members);
                },
                else => unreachable,
            }
            slot.* = .{ .pointer_union = .{
                .gid = slot_gid,
                .analyte = analyte,
                .members = members,
            } };
            return;
        }

        const copied_gid = refinements.valueCopy(source_gid) catch @panic("out of memory");
        const copied = refinements.at(copied_gid).*;
        // valueCopy can grow the table, so the earlier slot pointer may be stale.
        const current_slot = refinements.at(slot_gid);
        current_slot.* = copied;
        switch (current_slot.*) {
            .void, .noreturn, .unimplemented => {},
            inline else => |*data| data.gid = slot_gid,
        }
        refinements.at(copied_gid).* = .{ .unimplemented = {} };
    }

    fn handleHashMapInit(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap init missing allocator");
        const result_gid = requireResult(state, index, "hashmap init");
        const result = state.refinements.at(result_gid);
        if (result.* != .hashmap) @panic("hashmap init result is not privileged hashmap");
        const raw_allocator_gid = srcGid(state, args[0]) orelse @panic("hashmap init allocator has no refinement");
        const raw_allocator = state.refinements.at(raw_allocator_gid);
        const allocator_gid = if (raw_allocator.* == .pointer) raw_allocator.pointer.info.to else raw_allocator_gid;
        if (state.refinements.at(allocator_gid).* != .allocator) @panic("hashmap init argument is not allocator");
        result.hashmap.allocator_gid = allocator_gid;
    }

    fn handleHashMapGetPtr(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap getPtr missing self");
        const map_gid = getHashMapGid(state, args[0]) orelse @panic("hashmap getPtr self is not privileged hashmap");
        const map = state.refinements.at(map_gid).hashmap;
        const result_gid = requireResult(state, index, "hashmap getPtr");
        const result = state.refinements.at(result_gid);
        if (result.* != .optional) @panic("hashmap getPtr result is not optional");
        const pointer_gid = result.optional.to;
        if (state.refinements.at(pointer_gid).* != .pointer) @panic("hashmap getPtr payload is not pointer");
        const value_gid = composeHashMapEntries(state, map_gid, .value) catch @panic("out of memory") orelse return;
        // Composing entries can grow the table, so look the pointer up afterwards.
        const pointer = state.refinements.at(pointer_gid);
        pointer.pointer.info.to = value_gid;

        const metadata_ms = state.refinements.at(map_gid).hashmap.analyte.memory_safety orelse
            @panic("hashmap getPtr before storage initialization");
        pointer.pointer.analyte.memory_safety = switch (metadata_ms) {
            .allocated => |a| .{ .allocated = .{
                .trace = a.trace,
                .root_gid = map.metadata_gid,
                .allocator_gid = a.allocator_gid,
                .type_id = a.type_id,
                .freed = a.freed,
                .from_caller = a.from_caller,
            } },
            else => metadata_ms,
        };
    }

    fn handleHashMapGet(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) @panic("hashmap get missing self");
        const map_gid = getHashMapGid(state, args[0]) orelse @panic("hashmap get self is not privileged hashmap");
        const map = state.refinements.at(map_gid);
        if (map.* != .hashmap) @panic("hashmap get self is not privileged hashmap");
        const result_gid = requireResult(state, index, "hashmap get");
        const result = state.refinements.at(result_gid);
        if (result.* != .optional) @panic("hashmap get result is not optional");
        const value_gid = composeHashMapEntries(state, map_gid, .value) catch @panic("out of memory") orelse return;
        // Composing entries can grow the table, so look the result up again.
        state.refinements.at(result_gid).optional.to = value_gid;
    }

    fn handleHashMapManagedDeinit(state: State, args: []const tag.Src) void {
        if (args.len < 1) return;
        const map_gid = getHashMapGid(state, args[0]) orelse return;
        const map = state.refinements.at(map_gid);
        if (map.* != .hashmap) return;
        const ms = map.hashmap.analyte.memory_safety orelse return;
        if (ms != .allocated) return;
        var allocation = ms.allocated;
        if (allocation.freed == null) allocation.freed = .{ .trace = state.ctx.captureTrace() };
        setFreedForEquivalentAllocations(state.refinements, allocation);
    }

    fn srcGid(state: State, src: tag.Src) ?Gid {
        return switch (src) {
            .inst => |inst| state.results[inst].refinement,
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
    }

    fn getHashMapGid(state: State, src: tag.Src) ?Gid {
        const gid = srcGid(state, src) orelse return null;
        const ref = state.refinements.at(gid);
        if (ref.* == .hashmap) return gid;
        if (ref.* == .pointer and state.refinements.at(ref.pointer.info.to).* == .hashmap) return ref.pointer.info.to;
        return gid;
    }

    fn getHashMapMetadataPointerGid(state: State, src: tag.Src) Gid {
        const self_gid = switch (src) {
            .inst => |inst| state.results[inst].refinement orelse
                std.debug.panic("hashmap_header: self instruction {d} has no refinement", .{inst}),
            .interned => |interned| state.refinements.getGlobal(interned.ip_idx) orelse
                std.debug.panic("hashmap_header: self interned {d} has no global refinement", .{interned.ip_idx}),
            .fnptr => @panic("hashmap_header: self cannot be a function pointer"),
        };
        const self_ref = state.refinements.at(self_gid);
        const struct_gid = switch (self_ref.*) {
            .pointer => |p| p.info.to,
            .@"struct" => self_gid,
            else => |t| std.debug.panic("hashmap_header: expected self struct or pointer to struct, got {s}", .{@tagName(t)}),
        };
        const struct_ref = state.refinements.at(struct_gid);
        if (struct_ref.* != .@"struct") {
            std.debug.panic("hashmap_header: expected self pointee struct, got {s}", .{@tagName(struct_ref.*)});
        }
        if (struct_ref.@"struct".fields.len == 0) {
            @panic("hashmap_header: self struct has no metadata field");
        }

        var metadata_gid = struct_ref.@"struct".fields[0];
        const first_ref = state.refinements.at(metadata_gid);
        if (first_ref.* == .@"struct") {
            if (first_ref.@"struct".fields.len == 0) {
                @panic("hashmap_header: managed map has empty unmanaged field");
            }
            metadata_gid = first_ref.@"struct".fields[0];
        }
        const metadata_ref = state.refinements.at(metadata_gid);
        if (metadata_ref.* != .optional) {
            std.debug.panic("hashmap_header: expected metadata optional, got {s}", .{@tagName(metadata_ref.*)});
        }
        return metadata_ref.optional.to;
    }

    /// RetPtr creates a return value entity via typeToRefinement for struct/union returns
    pub fn ret_ptr(state: State, index: usize, params: anytype) !void {
        // RetPtr creates a return value entity via typeToRefinement for struct/union returns.
        // That entity starts with .placeholder memory_safety - set to .stack since it's a
        // local stack value used to build the return value.
        _ = params;
        const ptr_ref_idx = state.results[index].refinement orelse return;
        const ptr_ref = state.refinements.at(ptr_ref_idx);
        if (ptr_ref.* != .pointer) return;
        const stack_ms: MemorySafety = .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } };
        // Set stack memory_safety on the pointer itself
        ptr_ref.pointer.analyte.memory_safety = stack_ms;
        // Set stack memory_safety on the pointee (the return value entity)
        paintSpatialMemory(state.refinements, ptr_ref.pointer.info.to, stack_ms);
        initPointerTargetsPlaceholder(state.refinements, ptr_ref.pointer.info.to);
    }

    /// ErrunionPayloadPtrSet creates a new pointer to the payload - initialize memory_safety
    pub fn errunion_payload_ptr_set(state: State, index: usize, params: anytype) !void {
        _ = params;
        const ref_idx = state.results[index].refinement orelse return;
        paintSpatialMemory(state.refinements, ref_idx, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
    }

    /// The pointer to the payload is a new value. What it points to is where the optional is.
    pub fn optional_payload_ptr_set(state: State, index: usize, params: tag.OptionalPayloadPtrSet) !void {
        _ = params;
        paintSpatialMemory(state.refinements, state.results[index].refinement.?, .{ .stack = .{ .trace = state.ctx.captureTrace(), .root_gid = null } });
    }

    /// Initialize memory_safety on global variables.
    /// Sets .interned on the pointer and recursively on the pointee.
    pub fn init_global(
        refinements: *Refinements,
        ptr_gid: Gid,
        pointee_gid: Gid,
        ctx: *Context,
        is_undefined: bool,
        is_null_opt: bool,
        loc: tag.GlobalLocation,
        field_info: ?tag.GlobalFieldInfo,
    ) void {
        _ = ctx;
        _ = is_undefined; // Handled by undefined_safety.init_global
        _ = is_null_opt; // Handled by null_safety.init_global
        _ = field_info; // Handled by fieldparentptr_safety.init_global

        const meta = Meta{
            .function = "",
            .file = loc.file,
            .line = loc.line,
            .column = loc.column,
        };

        // Set .interned on the pointer itself
        const ptr_ref = refinements.at(ptr_gid);
        if (ptr_ref.* == .pointer) {
            ptr_ref.pointer.analyte.memory_safety = .{ .interned = meta };
        }

        // Set .interned recursively on the pointee
        paintSpatialMemory(refinements, pointee_gid, .{ .interned = meta });
        initPointerTargetsPlaceholder(refinements, pointee_gid);
    }

    // =========================================================================
    // Runtime Call Filter
    // =========================================================================
    //
    // Called for every function call to determine if this module should intercept.
    // Returns true if the call was handled (skip normal execution), false otherwise.
    // This replaces compile-time FQN shim dispatch with runtime pattern matching.
    // =========================================================================

    /// Runtime call filter for memory safety.
    /// Checks FQN patterns to intercept allocator/arena operations.
    /// Returns true if intercepted (handled), false to continue with normal execution.
    pub fn call(
        state: State,
        index: usize,
        return_type: tag.Type,
        args: []const tag.Src,
        fqn: []const u8,
    ) anyerror!bool {
        // std.process.Args.iterate constructs an iterator from OS-owned argv state. CLR
        // treats the iterator as an opaque scalar/interned boundary instead of
        // modeling its private stdlib layout. The self argument to skip/next is
        // already constrained by Zig's type checker and member-call lowering, so
        // this override should not grow a custom runtime token type.
        if (gates.isProcessArgsInit(fqn)) {
            try handleProcessArgsInit(state, index);
            return true;
        }

        if (gates.isProcessArgsSkip(fqn)) {
            requireProcessArgsSelf(args);
            setResultStack(state, index);
            return true;
        }

        if (gates.isProcessArgsNext(fqn)) {
            requireProcessArgsSelf(args);
            handleProcessArgsNext(state, index);
            return true;
        }

        if (gates.isAllocatorCreate(fqn)) {
            try handleAllocCreate(state, index, args);
            return true;
        }

        if (gates.isAllocatorDestroy(fqn)) {
            try handleAllocDestroy(state, index, args);
            return true;
        }

        if (gates.isAllocatorAlloc(fqn)) {
            try handleAllocAlloc(state, index, args);
            return true;
        }

        // alignedAlloc is same as alloc, just different FQN pattern
        if (gates.isAllocatorAlignedAlloc(fqn)) {
            try handleAllocAlloc(state, index, args);
            return true;
        }

        if (gates.isAllocatorFree(fqn)) {
            try handleAllocFree(state, index, args);
            return true;
        }

        // resize returns bool (success/failure), produces scalar - no memory tracking needed
        if (gates.isAllocatorResize(fqn)) {
            setResultStack(state, index);
            return true;
        }

        // realloc: frees old slice, allocates new slice
        if (gates.isAllocatorRealloc(fqn)) {
            try handleAllocRealloc(state, index, args);
            return true;
        }

        // remap: attempts to resize in place and returns null on failure.
        // For spatial memory we treat this as a no-op: old memory remains valid,
        // and success preserves identity rather than creating a new allocation.
        if (gates.isAllocatorRemap(fqn)) {
            try handleAllocRemap(state, index, args);
            return true;
        }

        if (gates.isMemAsBytes(fqn)) {
            handleMemAsBytes(state, index, args);
            return true;
        }

        if (gates.isHashMapMetadataMutator(fqn)) {
            return true;
        }

        if (gates.isHashMapInit(fqn)) {
            handleHashMapInit(state, index, args);
            return true;
        }

        if (gates.isHashMapGetPtr(fqn)) {
            handleHashMapGetPtr(state, index, args);
            return true;
        }

        if (gates.isHashMapGet(fqn)) {
            handleHashMapGet(state, index, args);
            return true;
        }

        if (gates.isHashMapContains(fqn)) {
            setResultStack(state, index);
            return true;
        }

        if (gates.isHashMapManagedDeinit(fqn)) {
            handleHashMapManagedDeinit(state, args);
            return true;
        }

        if (gates.isHashMapStorageMutator(fqn)) {
            if (gates.isHashMapManagedPut(fqn)) {
                try handleHashMapManagedPut(state, args);
            }
            return true;
        }

        if (gates.isHashMapDeallocate(fqn)) {
            handleHashMapDeallocate(state, args);
            return true;
        }

        if (gates.isHashMapKeysOrValues(fqn)) {
            try handleHashMapPointerAccessor(state, index, args);
            return true;
        }

        if (gates.isHashMapValueIterator(fqn)) {
            try handleHashMapValueIterator(state, index, args);
            return true;
        }

        if (gates.isHashMapIterator(fqn)) {
            handleHashMapIterator(state, index, args);
            return true;
        }

        if (gates.isHashMapIteratorNext(fqn)) {
            handleHashMapIteratorNext(state, index, args);
            return true;
        }

        if (gates.isHashMapFieldIteratorNext(fqn)) {
            handleHashMapFieldIteratorNext(state, index, args);
            return true;
        }

        // ArenaAllocator.init: creates arena, checks child allocator not deinited
        if (gates.isArenaInit(fqn)) {
            try handleArenaInit(state, index, args);
            return true;
        }

        // ArenaAllocator.deinit: marks arena and all its allocations as freed
        if (gates.isArenaDeinit(fqn)) {
            try handleArenaDeinit(state, index, args);
            return true;
        }

        // GeneralPurposeAllocator.deinit: skip analysis, stdlib uses safe @ptrCast patterns
        // that trigger false positives (pointer arithmetic on single-item after @ptrCast to [*])
        if (gates.isGpaDeinit(fqn)) {
            setResultStack(state, index);
            return true;
        }

        // MkAllocator: call returns std.mem.Allocator
        // The allocator refinement is already created by typeToRefinement.
        // We just need to link it to the arena if this is ArenaAllocator.allocator().
        if (return_type == .allocator) {
            try handleMkAllocator(state, index, args, fqn);
            return true;
        }

        // bufPrint/bufPrintZ: returns slice into first arg (buffer)
        // Propagate buffer's memory_safety to returned slice
        if (gates.isFmtBufPrint(fqn) or gates.isFmtBufPrintZ(fqn)) {
            try handleBufPrint(state, index, args);
            return true;
        }

        // Formatter functions - check tuple args for use-after-free
        if (gates.isFormatter(fqn)) {
            try handleFormatter(state, args);
            return true; // Intercept - stub is generated
        }

        return false;
    }

    fn handleProcessArgsInit(state: State, index: usize) !void {
        const result_gid = try Inst.clobberInst(state.refinements, state.results, index, .{ .scalar = .{
            .analyte = .{
                .undefined_safety = .{ .defined = {} },
                .memory_safety = .{ .interned = state.ctx.meta },
            },
        } });
        _ = result_gid;
    }

    fn handleProcessArgsNext(state: State, index: usize) void {
        const result_gid = requireResult(state, index, "memory_safety.process_args_next");
        const ms: MemorySafety = .{ .interned = state.ctx.meta };
        paintSpatialMemory(state.refinements, result_gid, ms);
        paintProcessArgsReturnedMemory(state.refinements, result_gid, ms);
    }

    fn paintProcessArgsReturnedMemory(refinements: *Refinements, gid: Gid, ms: MemorySafety) void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .pointer => |p| paintSpatialMemory(refinements, p.info.to, ms),
            .pointer_union => |p| {
                for (p.members) |member| paintSpatialMemory(refinements, member.to, ms);
            },
            .optional => |o| paintProcessArgsReturnedMemory(refinements, o.to, ms),
            .errorunion => |e| paintProcessArgsReturnedMemory(refinements, e.to, ms),
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    paintProcessArgsReturnedMemory(refinements, field_gid, ms);
                }
            },
            .@"union" => |u| {
                for (u.fields) |maybe_field_gid| {
                    if (maybe_field_gid) |field_gid| {
                        paintProcessArgsReturnedMemory(refinements, field_gid, ms);
                    }
                }
            },
            .recursive => |r| {
                if (r.to != 0) {
                    paintProcessArgsReturnedMemory(refinements, r.to, ms);
                }
            },
            .scalar, .allocator, .hashmap, .fnptr, .void, .noreturn, .unimplemented => {},
        }
    }

    fn requireProcessArgsSelf(args: []const tag.Src) void {
        if (args.len < 1) @panic("process args iterator operation missing self argument");
        switch (args[0]) {
            .inst, .interned => {},
            .fnptr => @panic("process args iterator self cannot be a function pointer"),
        }
    }

    /// std.mem.asBytes structural raw-byte pointer shaping is handled by Inst.call.
    /// This analysis only propagates memory metadata from the source pointer value.
    fn handleMemAsBytes(state: State, index: usize, args: []const tag.Src) void {
        if (args.len < 1) return;

        const results = state.results;
        const refinements = state.refinements;

        const src_ptr_gid: Gid = switch (args[0]) {
            .inst => |inst| results[inst].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return,
        };
        const src_ptr_ref = refinements.at(src_ptr_gid);
        if (src_ptr_ref.* != .pointer) return;

        const result_gid = results[index].refinement orelse return;
        const result_ref = refinements.at(result_gid);
        if (result_ref.* != .pointer) return;
        if (src_ptr_ref.pointer.analyte.memory_safety) |ms| {
            result_ref.pointer.analyte.memory_safety = ms;
        }
    }

    /// Handle bufPrint/bufPrintZ - returns slice into buffer (first arg)
    /// Propagate buffer's memory_safety to returned slice
    fn handleBufPrint(state: State, index: usize, args: []const tag.Src) !void {
        const results = state.results;
        const refinements = state.refinements;

        // First check all args for use-after-free
        try handleFormatter(state, args);

        // Get the buffer's memory_safety from args[0]
        // Buffer is a slice (pointer -> region)
        if (args.len == 0) return;
        const buf_gid: Gid = switch (args[0]) {
            .inst => |inst| results[inst].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return, // e.g. undefined, there is no buffer
            .fnptr => return,
        };
        const buf_ref = refinements.at(buf_gid);
        if (buf_ref.* != .pointer) return;
        const buf_ms = buf_ref.pointer.analyte.memory_safety orelse return;

        // Get the return value refinement (errorunion -> pointer)
        const result_gid = results[index].refinement orelse return;
        const result_ref = refinements.at(result_gid);
        if (result_ref.* != .errorunion) return;

        const payload_gid = result_ref.errorunion.to;
        const payload_ref = refinements.at(payload_gid);
        if (payload_ref.* != .pointer) return;

        // Propagate buffer's memory_safety to the returned slice
        switch (buf_ms) {
            .stack => |stack| {
                refinements.at(payload_gid).pointer.analyte.memory_safety = .{
                    .stack = .{
                        .trace = stack.trace,
                        .name = stack.name,
                        .root_gid = stack.root_gid,
                    },
                };
            },
            .allocated => |alloc_ms| {
                refinements.at(payload_gid).pointer.analyte.memory_safety = .{
                    .allocated = .{
                        .trace = alloc_ms.trace,
                        .allocator_gid = alloc_ms.allocator_gid,
                        .type_id = alloc_ms.type_id,
                        .root_gid = buf_gid, // Derived from buffer
                        .freed = alloc_ms.freed,
                        .from_caller = alloc_ms.from_caller,
                        .name_at_alloc = alloc_ms.name_at_alloc,
                    },
                };
            },
            .interned => |meta| {
                paintSpatialMemory(refinements, payload_gid, .{ .interned = meta });
            },
            .error_stub => {},
            .placeholder => std.debug.panic("placeholder in memset - buffer not initialized", .{}),
        }

        // Also propagate to the region if it exists
        if (payload_ref.pointer.info.to != 0) {
            const region_gid = payload_ref.pointer.info.to;
            const region_ref = refinements.at(region_gid);
            if (region_ref.getMultiplicity() == .region) {
                switch (buf_ms) {
                    .stack => |stack| {
                        getAnalytePtr(region_ref).memory_safety = .{ .stack = stack };
                    },
                    .allocated => |alloc_ms| {
                        getAnalytePtr(region_ref).memory_safety = .{ .allocated = alloc_ms };
                    },
                    .interned => |meta| {
                        paintSpatialMemory(refinements, region_gid, .{ .interned = meta });
                    },
                    .error_stub => {},
                    .placeholder => {}, // Already panicked above
                }
            }
        }
    }

    /// Handle formatter functions - check all args recursively for use-after-free
    fn handleFormatter(state: State, args: []const tag.Src) !void {
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        for (args) |src| {
            const arg_gid: Gid = switch (src) {
                // Inst args must have refinements
                .inst => |inst| results[inst].refinement.?,
                // Interned args are comptime - no memory safety issues possible
                .interned => continue,
                // Function pointers don't have memory safety concerns
                .fnptr => continue,
            };
            try checkUseAfterFreeRecursive(refinements, arg_gid, ctx);
        }
    }

    /// Recursively check a refinement for use-after-free (for tuple/struct args)
    fn checkUseAfterFreeRecursive(refinements: *Refinements, gid: Gid, ctx: *Context) !void {
        const ref = refinements.at(gid);
        switch (ref.*) {
            .pointer => |p| {
                const ms = p.analyte.memory_safety orelse return;
                switch (ms) {
                    .allocated => |alloc_state| {
                        if (alloc_state.freed) |freed| {
                            return reportUseAfterFree(ctx, alloc_state, freed);
                        }
                    },
                    .stack, .interned, .error_stub, .placeholder => {},
                }
            },
            .pointer_union => |p| {
                for (p.members) |member| {
                    try checkUseAfterFreeRecursive(refinements, member.to, ctx);
                }
            },
            .@"struct" => |s| {
                for (s.fields) |field_gid| {
                    try checkUseAfterFreeRecursive(refinements, field_gid, ctx);
                }
            },
            .@"union" => |u| {
                for (u.fields) |field_gid_opt| {
                    if (field_gid_opt) |field_gid| {
                        try checkUseAfterFreeRecursive(refinements, field_gid, ctx);
                    }
                }
            },
            .optional => |o| try checkUseAfterFreeRecursive(refinements, o.to, ctx),
            .hashmap => |h| {
                try checkUseAfterFreeRecursive(refinements, h.metadata_gid, ctx);
                for (h.entries) |entry| {
                    try checkUseAfterFreeRecursive(refinements, entry.key, ctx);
                    try checkUseAfterFreeRecursive(refinements, entry.value, ctx);
                }
            },
            .errorunion => |e| try checkUseAfterFreeRecursive(refinements, e.to, ctx),
            .scalar, .allocator, .fnptr, .void, .noreturn, .unimplemented, .recursive => {},
        }
    }

    /// Handle mem.Allocator.create calls.
    /// The return structure (errorunion→ptr→pointee) is already created by Inst.call.
    /// We set memory_safety on the structure to track the allocation.
    fn handleAllocCreate(state: State, index: usize, args: []const tag.Src) !void {
        // Result is errorunion -> ptr -> pointee (created by Inst.call via typeToRefinement)
        const eu_idx = state.results[index].refinement orelse return;
        const eu_ref = state.refinements.at(eu_idx);
        if (eu_ref.* != .errorunion) return; // Safety check
        const eu = &eu_ref.errorunion;
        const ptr_ref = eu.to;
        const ptr = &state.refinements.at(ptr_ref).pointer;
        const pointee_ref = ptr.info.to;

        if (args.len == 0) return;
        const alloc_id = try resolveAllocatingAllocator(state, args[0], "allocator_create");

        // The errorunion and pointer are fresh computed values on the stack.
        // paintSpatialMemory traverses errorunion.to (the pointer) but stops at pointer.to.
        paintSpatialMemory(state.refinements, eu_idx, .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } });

        // Set allocation state recursively on the pointee (the actual heap data)
        paintSpatialMemory(state.refinements, pointee_ref, .{ .allocated = .{
            .trace = state.ctx.captureTrace(),
            .allocator_gid = alloc_id.gid,
            .type_id = alloc_id.type_id,
            .root_gid = null,
        } });

        // Initialize any nested pointer targets in the pointee to placeholder
        initPointerTargetsPlaceholder(state.refinements, pointee_ref);
    }

    /// Handle mem.Allocator.destroy calls.
    /// Marks the pointed-to memory as freed after checking for errors.
    fn handleAllocDestroy(state: State, index: usize, args: []const tag.Src) !void {
        _ = index; // destroy returns void, no need to set result
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // destroy signature: destroy(self, ptr) -> args[0]=allocator, args[1]=ptr
        if (args.len < 2) return;

        // Resolve ptr source to get the pointer's refinement index
        const ptr_idx: Gid = switch (args[1]) {
            .inst => |inst| results[inst].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse {
                // Trying to free a pointer to a global variable
                return reportFreeGlobalMemory(ctx);
            },
            .fnptr => {
                // Trying to free an interned constant pointer (e.g., pointer to global)
                return reportFreeGlobalMemory(ctx);
            },
        };
        const ptr_refinement = refinements.at(ptr_idx);
        if (ptr_refinement.* == .pointer_union) {
            const destroy_allocator = resolveAllocatorIdentity(results, refinements, args[0], "allocator_destroy") orelse return error.InvalidAllocator;

            // Validate every candidate before changing any free state. A destructive
            // operation through a multipointer is only valid when every possible
            // source is a compatible create allocation from this exact allocator.
            for (ptr_refinement.pointer_union.members) |member| {
                try validateDestroyPointerMember(refinements, ctx, member, destroy_allocator);
            }

            const ptr_inst: ?usize = switch (args[1]) {
                .inst => |inst| inst,
                else => null,
            };
            const free_meta: Free = .{
                .trace = ctx.captureTrace(),
                .name_at_free = if (ptr_inst) |inst| ctx.buildPathName(results, refinements, inst) else null,
            };
            for (ptr_refinement.pointer_union.members) |member| {
                setFreedRecursive(refinements, member.to, free_meta);
            }
            return;
        }
        if (ptr_refinement.* != .pointer) return; // Safety check
        if (ptr_refinement.pointer.analyte.memory_safety) |ptr_ms| {
            switch (ptr_ms) {
                .interned => {
                    const pointee_ref = refinements.at(ptr_refinement.pointer.info.to);
                    const pointee_ms = switch (pointee_ref.*) {
                        .void, .noreturn, .unimplemented => null,
                        else => getAnalytePtr(pointee_ref).memory_safety,
                    };
                    if (pointee_ms == null or pointee_ms.? != .allocated) {
                        return reportFreeGlobalMemory(ctx);
                    }
                },
                .placeholder => return error.InvalidReallocInput,
                .allocated, .stack, .error_stub => {},
            }
        }
        if (isFieldPointer(refinements, ptr_idx)) {
            if (ptr_refinement.pointer.analyte.memory_safety) |ptr_ms| {
                switch (ptr_ms) {
                    .stack => |sp| return reportFreeFieldPointerStack(ctx, sp),
                    .allocated => |a| return reportFreeFieldPointer(ctx, a),
                    .interned => return reportFreeGlobalMemory(ctx),
                    .error_stub => return,
                    .placeholder => return error.InvalidReallocInput,
                }
            }
            return reportFreeFieldPointerStack(ctx, .{ .trace = ctx.captureTrace(), .root_gid = null });
        }

        // Get the pointee entity via ptr.info.to
        const pointee_idx = ptr_refinement.pointer.info.to;
        const pointee = refinements.at(pointee_idx);
        const pointee_analyte = getAnalytePtr(pointee);

        // Get memory_safety from pointee
        const ms = &(pointee_analyte.memory_safety orelse return);

        switch (ms.*) {
            .stack => |sp| {
                // Check if this is a field pointer (root_gid != null means it's a field)
                if (sp.root_gid != null) {
                    return reportFreeFieldPointerStack(ctx, sp);
                }
                return reportFreeStackMemory(ctx, sp);
            },
            .interned => return reportFreeGlobalMemory(ctx),
            .error_stub => return,
            // Placeholder = never allocated. Can't free what was never allocated.
            // This is an infeasible code path in our conservative analysis.
            .placeholder => return error.InvalidReallocInput,
            .allocated => {},
        }

        const a = ms.allocated;

        // Check if this is a field pointer (root_gid != null means it's a field, can't free directly)
        if (a.root_gid != null) {
            return reportFreeFieldPointer(ctx, a);
        }

        if (freeSite(ptr_refinement.pointer.info, a)) |previous_free| {
            return reportDoubleFree(ctx, a, previous_free);
        }

        // Get allocator GID and type_id for mismatch detection
        var destroy_allocator_gid: ?Gid = null;
        var destroy_type_id: u32 = 0;
        if (args.len > 0) {
            switch (args[0]) {
                .inst => |inst| {
                    if (results[inst].refinement) |arg_gid| {
                        const ref = refinements.at(arg_gid);
                        if (ref.* != .allocator) return;
                        destroy_allocator_gid = arg_gid;
                        destroy_type_id = ref.allocator.type_id;
                    }
                },
                .interned => |interned| {
                    if (interned.ty != .allocator) return;
                    // getGlobal returns a pointer GID, follow it to get the allocator
                    const ptr_gid = refinements.getGlobal(interned.ip_idx) orelse {
                        std.debug.panic("allocator_destroy: interned allocator ip_idx={d} not registered as global", .{interned.ip_idx});
                    };
                    const agid = refinements.at(ptr_gid).pointer.info.to;
                    const alloc_ref = refinements.at(agid).allocator;
                    destroy_allocator_gid = agid;
                    destroy_type_id = alloc_ref.type_id;
                },
                .fnptr => {},
            }
        }

        // Check for allocator mismatch (only if destroy allocator GID is known)
        // Skip check if both type_ids are 0 (unknown) - can't verify without type info.
        // This happens when allocators are passed through function arguments without
        // going through MkAllocator, causing each load to create a new GID.
        if (destroy_allocator_gid) |dag| {
            if (a.allocator_gid != dag) {
                // GIDs differ - check if we can verify via type_id
                // If both type_ids are 0, we can't determine mismatch (skip check)
                // If both type_ids are non-zero and match, it's the same allocator type
                if (a.type_id != 0 or destroy_type_id != 0) {
                    if (a.type_id != destroy_type_id and !a.from_caller) {
                        return reportMismatchedAllocator(ctx, a, destroy_type_id);
                    }
                }
            }
        }

        // destroy expects single item (create), not slice (alloc)
        // Slice allocations have metadata ON the region; single-item have metadata on scalar/struct
        if (pointee.getMultiplicity() == .region and !a.from_caller) {
            return reportMethodMismatch(ctx, a, true, false);
        }

        // Mark as freed using setFreedRecursive to propagate to all fields
        // Get the inst for path building (if available)
        const ptr_inst: ?usize = switch (args[1]) {
            .inst => |inst| inst,
            else => null,
        };
        const free_meta: Free = .{
            .trace = ctx.captureTrace(),
            .name_at_free = if (ptr_inst) |inst| ctx.buildPathName(results, refinements, inst) else null,
        };
        setFreedRecursive(refinements, pointee_idx, free_meta);
    }

    fn validateDestroyPointerMember(
        refinements: *Refinements,
        ctx: *Context,
        member: Refinements.Refinement.PointerInfo,
        destroy_allocator: AllocatorIdentity,
    ) !void {
        const pointee = refinements.at(member.to);
        const ms = getAnalytePtr(pointee).memory_safety orelse return error.InvalidReallocInput;
        switch (ms) {
            .stack => |sp| {
                if (sp.root_gid != null) return reportFreeFieldPointerStack(ctx, sp);
                return reportFreeStackMemory(ctx, sp);
            },
            .interned => return reportFreeGlobalMemory(ctx),
            .error_stub => return error.InvalidReallocInput,
            .placeholder => return error.InvalidReallocInput,
            .allocated => |a| {
                if (a.root_gid != null) return reportFreeFieldPointer(ctx, a);
                if (freeSite(member, a)) |previous_free| return reportDoubleFree(ctx, a, previous_free);
                if (a.allocator_gid != destroy_allocator.gid and a.type_id != destroy_allocator.type_id and !a.from_caller) {
                    return reportMismatchedAllocator(ctx, a, destroy_allocator.type_id);
                }
                if (pointee.getMultiplicity() == .region and !a.from_caller) return reportMethodMismatch(ctx, a, true, false);
            },
        }
    }

    /// Handle mem.Allocator.alloc/dupe/dupeSentinel calls.
    /// The return structure (errorunion→ptr→region→element) is already created by Inst.call.
    /// We set memory_safety on the structure to track the slice allocation.
    fn handleAllocAlloc(state: State, index: usize, args: []const tag.Src) !void {
        // Result is errorunion -> pointer -> region -> element (created by Inst.call via typeToRefinement)
        const eu_idx = state.results[index].refinement orelse return;
        const eu_ref = state.refinements.at(eu_idx);
        if (eu_ref.* != .errorunion) return; // Safety check
        const eu = &eu_ref.errorunion;
        const ptr_ref = eu.to;
        const ptr_refinement = state.refinements.at(ptr_ref);
        if (ptr_refinement.* != .pointer) return; // Safety check
        const ptr = &ptr_refinement.pointer;
        const region_ref = ptr.info.to;
        const region_refinement = state.refinements.at(region_ref);
        if (region_refinement.getMultiplicity() != .region) return; // Safety check
        const element_ref = region_ref;

        // Get allocator GID, type_id, and arena_gid from the allocator argument
        var allocator_gid: ?Gid = null;
        var type_id: u32 = 0;
        var arena_gid: ?Gid = null;

        // Try to get allocator info from args[0] (the allocator)
        if (args.len > 0) {
            switch (args[0]) {
                .inst => |inst| {
                    if (state.results[inst].refinement) |arg_gid| {
                        const ref = state.refinements.at(arg_gid);
                        if (ref.* != .allocator) return;
                        allocator_gid = arg_gid;
                        type_id = ref.allocator.type_id;
                        if (ref.allocator.deinit) |deinit_meta| {
                            return reportAllocAfterDeinit(state.ctx, deinit_meta);
                        }
                        arena_gid = ref.allocator.arena_gid;
                    }
                },
                .interned => |interned| {
                    // Allocators must be registered as globals
                    if (interned.ty != .allocator) return;
                    // getGlobal returns a pointer GID, follow it to get the allocator
                    const ptr_gid = state.refinements.getGlobal(interned.ip_idx) orelse {
                        std.debug.panic("allocator_alloc: interned allocator ip_idx={d} not registered as global", .{interned.ip_idx});
                    };
                    const agid = state.refinements.at(ptr_gid).pointer.info.to;
                    const alloc_ref = state.refinements.at(agid).allocator;
                    allocator_gid = agid;
                    type_id = alloc_ref.type_id;
                    if (alloc_ref.deinit) |deinit_meta| {
                        return reportAllocAfterDeinit(state.ctx, deinit_meta);
                    }
                    arena_gid = alloc_ref.arena_gid;
                },
                .fnptr => {},
            }
        }

        // Check if allocating from a deinited arena
        if (arena_gid) |agid| {
            if (findAllocatorForArena(state.refinements, agid)) |alloc_ref| {
                if (alloc_ref.deinit) |deinit_meta| {
                    return reportAllocAfterDeinit(state.ctx, deinit_meta);
                }
            }
        }

        // If we reach here, allocator_gid must be set
        const agid = allocator_gid orelse return;

        const alloc_base: AllocatedBase = .{
            .trace = state.ctx.captureTrace(),
            .allocator_gid = agid,
            .type_id = type_id,
            .root_gid = null,
        };

        // The errorunion and pointer (inside errorunion) are fresh computed values on the stack.
        // paintSpatialMemory traverses errorunion.to but not pointer.to, so region stays unaffected.
        paintSpatialMemory(state.refinements, eu_idx, .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } });

        // Set memory_safety on the region-multiplicity pointee.
        getAnalytePtr(region_refinement).memory_safety = .{
            .allocated = .{
                .trace = alloc_base.trace,
                .allocator_gid = alloc_base.allocator_gid,
                .type_id = type_id,
                .root_gid = null,
            },
        };

        // Set allocation state recursively on the element
        paintSpatialMemory(state.refinements, element_ref, .{ .allocated = .{
            .trace = alloc_base.trace,
            .allocator_gid = alloc_base.allocator_gid,
            .type_id = alloc_base.type_id,
            .root_gid = null,
        } });
    }

    const AllocatorIdentity = struct {
        gid: Gid,
        type_id: u32,
    };

    fn resolveAllocatorIdentity(
        results: []Inst,
        refinements: *Refinements,
        src: tag.Src,
        comptime panic_name: []const u8,
    ) ?AllocatorIdentity {
        return switch (src) {
            .inst => |inst| blk: {
                const arg_gid = results[inst].refinement orelse break :blk null;
                const ref = refinements.at(arg_gid);
                if (ref.* != .allocator) break :blk null;
                break :blk .{ .gid = arg_gid, .type_id = ref.allocator.type_id };
            },
            .interned => |interned| blk: {
                if (interned.ty != .allocator) break :blk null;
                const ptr_gid = refinements.getGlobal(interned.ip_idx) orelse {
                    std.debug.panic("{s}: interned allocator ip_idx={d} not registered as global", .{ panic_name, interned.ip_idx });
                };
                const agid = refinements.at(ptr_gid).pointer.info.to;
                const alloc_ref = refinements.at(agid).allocator;
                break :blk .{ .gid = agid, .type_id = alloc_ref.type_id };
            },
            .fnptr => null,
        };
    }

    fn resolveAllocatingAllocator(state: State, src: tag.Src, comptime panic_name: []const u8) !AllocatorIdentity {
        const alloc_id = resolveAllocatorIdentity(state.results, state.refinements, src, panic_name) orelse return error.InvalidAllocator;
        const alloc_ref = state.refinements.at(alloc_id.gid).allocator;
        if (alloc_ref.deinit) |deinit_meta| {
            return reportAllocAfterDeinit(state.ctx, deinit_meta);
        }
        if (alloc_ref.arena_gid) |arena_gid| {
            if (findAllocatorForArena(state.refinements, arena_gid)) |arena_alloc_ref| {
                if (arena_alloc_ref.deinit) |deinit_meta| {
                    return reportAllocAfterDeinit(state.ctx, deinit_meta);
                }
            }
        }
        return alloc_id;
    }

    fn freeSliceLike(state: State, allocator_src: tag.Src, slice_src: tag.Src, allow_interned_noop: bool) !AllocatorIdentity {
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Debug output will be added when we hit the error path

        const ptr_idx: Gid = switch (slice_src) {
            .inst => |inst| results[inst].refinement orelse return error.InvalidReallocInput,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse {
                if (interned.ty == .pointer and interned.ty.pointer.empty) {
                    return resolveAllocatorIdentity(results, refinements, allocator_src, "allocator_free") orelse error.InvalidReallocInput;
                }
                if (allow_interned_noop) return error.InternedNoOp;
                return reportFreeGlobalMemory(ctx);
            },
            .fnptr => {
                if (allow_interned_noop) return error.InternedNoOp;
                return reportFreeGlobalMemory(ctx);
            },
        };
        const ptr_refinement = refinements.at(ptr_idx);
        if (ptr_refinement.* == .pointer_union) {
            const alloc_id = resolveAllocatorIdentity(results, refinements, allocator_src, "allocator_free") orelse return error.InvalidReallocInput;
            const members = ptr_refinement.pointer_union.members;
            // A slice that starts as a constant (items = &.{}) and is allocated on some
            // path is freed unconditionally: freeing an empty slice is a no-op. Lengths
            // aren't tracked, so a non-empty constant is let through here as well.
            const has_allocated = for (members) |member| {
                if (isAllocatedMember(refinements, member)) break true;
            } else false;
            for (members) |member| {
                if (isInternedMember(refinements, member) and (has_allocated or member.empty)) continue;
                if (has_allocated and isImpossibleMember(refinements, member)) continue;
                try validateFreePointerMember(refinements, ctx, member, alloc_id, allow_interned_noop);
            }
            const slice_inst: ?usize = switch (slice_src) {
                .inst => |inst| inst,
                else => null,
            };
            const free_meta: Free = .{
                .trace = ctx.captureTrace(),
                .name_at_free = if (slice_inst) |inst| ctx.buildPathName(results, refinements, inst) else null,
            };
            for (ptr_refinement.pointer_union.members) |member| {
                setFreedRecursive(refinements, member.to, free_meta);
            }
            return alloc_id;
        }
        if (ptr_refinement.* != .pointer) return error.InvalidReallocInput;

        // There is no memory behind an empty constant slice, so there is nothing to free
        if (ptr_refinement.pointer.info.empty and isInternedMember(refinements, ptr_refinement.pointer.info)) {
            return resolveAllocatorIdentity(results, refinements, allocator_src, "allocator_free") orelse error.InvalidReallocInput;
        }

        if (ptr_refinement.pointer.analyte.memory_safety) |ptr_ms| {
            switch (ptr_ms) {
                .allocated => |a| {
                    // C code passes the start of an array without its length, so it is sliced before it is freed
                    if (a.root_gid != null and !isFromCaller(refinements, ptr_refinement.pointer.info.to)) return reportFreeFieldPointer(ctx, a);
                },
                .stack => |s| {
                    if (s.root_gid != null) return reportFreeFieldPointerStack(ctx, s);
                },
                // The pointer is a constant or is stored in a global. What a global points to can
                // still be an allocation.
                .interned => if (!isAllocatedMember(refinements, ptr_refinement.pointer.info)) return reportFreeGlobalMemory(ctx),
                .error_stub => {
                    return error.InternedNoOp;
                },
                // Placeholder = never allocated - infeasible code path
                .placeholder => return error.InvalidReallocInput,
            }
        }

        const pointee_idx = ptr_refinement.pointer.info.to;
        const pointee_ref = refinements.at(pointee_idx);
        const pointee_analyte: *Analyte = getAnalytePtr(pointee_ref);
        if (pointee_analyte.memory_safety) |*ms| {
            switch (ms.*) {
                .allocated => {
                    if (pointee_ref.getMultiplicity() != .region and !isByteView(ptr_refinement.pointer.info) and !ms.allocated.from_caller) {
                        return reportMethodMismatch(ctx, ms.allocated, false, true);
                    }
                },
                .stack => |sp| return reportFreeStackMemory(ctx, sp),
                .interned => {
                    if (allow_interned_noop) return error.InternedNoOp;
                    return reportFreeGlobalMemory(ctx);
                },
                .error_stub => {
                    return error.InternedNoOp;
                },
                .placeholder => return error.InvalidReallocInput,
            }
        }

        const ms_ptr = &(pointee_analyte.memory_safety orelse return error.InvalidReallocInput);
        switch (ms_ptr.*) {
            .stack => |sp| return reportFreeStackMemory(ctx, sp),
            .interned => return reportFreeGlobalMemory(ctx),
            .error_stub => {
                return error.InternedNoOp;
            },
            // Placeholder = never allocated - infeasible code path
            .placeholder => return error.InvalidReallocInput,
            .allocated => {},
        }

        const a = ms_ptr.allocated;
        if (freeSite(ptr_refinement.pointer.info, a)) |previous_free| return reportDoubleFree(ctx, a, previous_free);

        const alloc_id = resolveAllocatorIdentity(results, refinements, allocator_src, "allocator_free") orelse return error.InvalidReallocInput;
        if (a.allocator_gid != alloc_id.gid) {
            if (a.type_id != 0 or alloc_id.type_id != 0) {
                if (a.type_id != alloc_id.type_id and !a.from_caller) {
                    return reportMismatchedAllocator(ctx, a, alloc_id.type_id);
                }
            }
        }

        const slice_inst: ?usize = switch (slice_src) {
            .inst => |inst| inst,
            else => null,
        };
        const free_meta: Free = .{
            .trace = ctx.captureTrace(),
            .name_at_free = if (slice_inst) |inst| ctx.buildPathName(results, refinements, inst) else null,
        };
        setFreedRecursive(refinements, pointee_idx, free_meta);
        return alloc_id;
    }

    fn isAllocatedMember(refinements: *Refinements, member: Refinements.Refinement.PointerInfo) bool {
        const ms = getAnalytePtr(refinements.at(member.to)).memory_safety orelse return false;
        return ms == .allocated;
    }

    fn isInternedMember(refinements: *Refinements, member: Refinements.Refinement.PointerInfo) bool {
        const ms = getAnalytePtr(refinements.at(member.to)).memory_safety orelse return false;
        return ms == .interned;
    }

    /// Whether a pointer can't have this value, e.g. the result of a remap that always fails because the slice was empty
    fn isImpossibleMember(refinements: *Refinements, member: Refinements.Refinement.PointerInfo) bool {
        const ms = getAnalytePtr(refinements.at(member.to)).memory_safety orelse return false; // not tracked
        return ms == .error_stub;
    }

    fn validateFreePointerMember(
        refinements: *Refinements,
        ctx: *Context,
        member: Refinements.Refinement.PointerInfo,
        allocator: AllocatorIdentity,
        allow_interned_noop: bool,
    ) !void {
        const pointee = refinements.at(member.to);
        const ms = getAnalytePtr(pointee).memory_safety orelse return error.InvalidReallocInput;
        switch (ms) {
            .stack => |sp| {
                if (sp.root_gid != null) return reportFreeFieldPointerStack(ctx, sp);
                return reportFreeStackMemory(ctx, sp);
            },
            .interned => return if (allow_interned_noop) error.InternedNoOp else reportFreeGlobalMemory(ctx),
            .error_stub => return error.InternedNoOp,
            .placeholder => return error.InvalidReallocInput,
            .allocated => |a| {
                if (a.root_gid != null) return reportFreeFieldPointer(ctx, a);
                if (freeSite(member, a)) |previous_free| return reportDoubleFree(ctx, a, previous_free);
                // Like the single-pointer check: an allocator passed through a call or a
                // field is a separate entity, so only a different type is a mismatch.
                if (a.allocator_gid != allocator.gid and a.type_id != allocator.type_id and !a.from_caller) {
                    return reportMismatchedAllocator(ctx, a, allocator.type_id);
                }
                if (pointee.getMultiplicity() != .region and !isByteView(member) and !a.from_caller) {
                    return reportMethodMismatch(ctx, a, false, true);
                }
            },
        }
    }

    fn paintAllocatedSliceResult(state: State, index: usize, allocator_gid: Gid, type_id: u32) !void {
        const refinements = state.refinements;
        const result_idx = state.results[index].refinement orelse return;
        const result_ref = refinements.at(result_idx);

        const new_ptr_idx: Gid = switch (result_ref.*) {
            .errorunion => |eu| blk: {
                refinements.at(result_idx).errorunion.analyte.memory_safety = .{ .stack = .{
                    .trace = state.ctx.captureTrace(),
                    .root_gid = null,
                } };
                break :blk eu.to;
            },
            .optional => |opt| blk: {
                refinements.at(result_idx).optional.analyte.memory_safety = .{ .stack = .{
                    .trace = state.ctx.captureTrace(),
                    .root_gid = null,
                } };
                break :blk opt.to;
            },
            else => return,
        };

        const new_ptr_ref = refinements.at(new_ptr_idx);
        if (new_ptr_ref.* != .pointer) return;
        const new_region_idx = new_ptr_ref.pointer.info.to;
        const new_region_ref = refinements.at(new_region_idx);
        if (new_region_ref.getMultiplicity() != .region) return;
        const new_element_ref = new_region_idx;

        getAnalytePtr(new_region_ref).memory_safety = .{ .allocated = .{
            .trace = state.ctx.captureTrace(),
            .allocator_gid = allocator_gid,
            .type_id = type_id,
            .root_gid = null,
        } };

        paintSpatialMemory(refinements, new_element_ref, .{ .allocated = .{
            .trace = state.ctx.captureTrace(),
            .allocator_gid = allocator_gid,
            .type_id = type_id,
            .root_gid = null,
        } });
    }

    /// Handle mem.Allocator.free calls.
    /// Marks the slice memory as freed after checking for errors.
    fn handleAllocFree(state: State, index: usize, args: []const tag.Src) !void {
        _ = index; // free returns void
        if (args.len < 2) return;
        _ = freeSliceLike(state, args[0], args[1], false) catch |err| switch (err) {
            error.InternedNoOp, error.InvalidReallocInput => return,
            else => return err,
        };
    }

    /// Handle mem.Allocator.realloc calls.
    /// Model as free(old) + alloc(new) to conservatively assume the allocation may move.
    fn handleAllocRealloc(state: State, index: usize, args: []const tag.Src) !void {
        if (args.len < 2) return;
        const alloc_id = freeSliceLike(state, args[0], args[1], false) catch |err| switch (err) {
            error.InternedNoOp, error.InvalidReallocInput => return,
            else => return err,
        };
        try paintAllocatedSliceResult(state, index, alloc_id.gid, alloc_id.type_id);
    }

    /// Handle mem.Allocator.remap calls.
    /// Spatially this is a no-op: success preserves the existing allocation identity,
    /// failure keeps the old allocation live.
    fn handleAllocRemap(state: State, index: usize, args: []const tag.Src) !void {
        _ = args;
        const result_gid = state.results[index].refinement orelse return;
        const refinements = state.refinements;

        // The return value (optional + payload) lives on the stack
        const stack_ms: MemorySafety = .{ .stack = .{
            .trace = state.ctx.captureTrace(),
            .root_gid = null,
        } };

        // Paint spatial memory: sets stack on optional, pointer (via optional.to traversal)
        paintSpatialMemory(refinements, result_gid, stack_ms);

        // Initialize pointer targets to placeholder if not already set
        // This handles the case where source was placeholder and we created a fresh slot
        initPointerTargetsPlaceholder(refinements, result_gid);
    }

    /// Handle ArenaAllocator.init() - creates an ArenaAllocator.
    /// Checks if the child allocator is from a deinited arena.
    fn handleArenaInit(state: State, index: usize, args: []const tag.Src) !void {
        const refinements = state.refinements;
        const ctx = state.ctx;

        // ArenaAllocator.init signature: init(child_allocator) -> args[0]=child_allocator
        // Check if child allocator is from a deinited arena
        if (args.len > 0) {
            const child_gid: ?Gid = switch (args[0]) {
                .inst => |idx| state.results[idx].refinement,
                .interned => |interned| refinements.getGlobal(interned.ip_idx),
                .fnptr => null, // compile-time allocators
            };

            if (child_gid) |gid| {
                const child_ref = refinements.at(gid);
                if (child_ref.* == .allocator) {
                    if (child_ref.allocator.deinit) |deinit_meta| {
                        return reportAllocAfterDeinit(ctx, deinit_meta);
                    }
                }
            }
        }

        // Initialize memory_safety on the result (ArenaAllocator struct)
        // Inst.call already created the refinement, we just re-initialize it
        if (state.results[index].refinement) |gid| {
            paintSpatialMemory(refinements, gid, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });
            // Initialize nested pointer targets to .placeholder
            initPointerTargetsPlaceholder(refinements, gid);
        }
    }

    /// Handle ArenaAllocator.deinit() - marks the arena as deinited.
    /// All allocations made via this arena will be considered freed during leak check.
    fn handleArenaDeinit(state: State, index: usize, args: []const tag.Src) !void {
        _ = index;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // ArenaAllocator.deinit signature: deinit(self: *ArenaAllocator) -> args[0]=arena
        if (args.len < 1) return;

        // Get the argument's refinement GID
        const arg_gid: ?Gid = switch (args[0]) {
            .inst => |idx| state.results[idx].refinement,
            .interned => |interned| refinements.getGlobal(interned.ip_idx),
            .fnptr => null,
        };
        const gid = arg_gid orelse return;
        const arg_ref = refinements.at(gid);

        // Get the target arena_gid to mark as deinited.
        // The arg may be either:
        // 1. A pointer to the arena - use pointer's pointee GID
        // 2. A loaded struct - search for matching arena by type_id
        const target_arena_gid: Gid = blk: {
            if (arg_ref.* == .pointer) {
                // Direct pointer - use pointee GID as the arena identifier
                break :blk arg_ref.pointer.info.to;
            } else if (arg_ref.* == .@"struct") {
                // Loaded struct - we need to find any allocator whose arena_gid
                // points to a struct with the same type_id
                const target_type_id = arg_ref.@"struct".type_id;
                for (refinements.list.items) |*ref| {
                    if (ref.* == .allocator) {
                        if (ref.allocator.arena_gid) |arena_struct_gid| {
                            const arena_ref = refinements.at(arena_struct_gid);
                            if (arena_ref.* == .@"struct" and arena_ref.@"struct".type_id == target_type_id) {
                                break :blk arena_struct_gid;
                            }
                        }
                    }
                }
                return; // No matching arena found
            } else {
                return;
            }
        };

        // Check for double-deinit by looking for any allocator already deinited
        for (refinements.list.items) |*ref| {
            if (ref.* == .allocator) {
                if (ref.allocator.arena_gid) |arena_struct_gid| {
                    if (arena_struct_gid == target_arena_gid) {
                        if (ref.allocator.deinit) |first_deinit| {
                            return reportDoubleDeinit(ctx, first_deinit);
                        }
                    }
                }
            }
        }

        // Mark ALL allocators that reference this arena as deinited.
        // This handles the case where arena.allocator() is called multiple times,
        // creating multiple allocator refinements that all point to the same arena.
        for (refinements.list.items) |*ref| {
            if (ref.* == .allocator) {
                if (ref.allocator.arena_gid) |arena_struct_gid| {
                    if (arena_struct_gid == target_arena_gid) {
                        ref.allocator.deinit = ctx.captureTrace();
                    }
                }
            }
        }
    }

    /// Handle MkAllocator: call returns std.mem.Allocator.
    /// The allocator refinement is already created by typeToRefinement in Inst.call.
    /// This handler links the allocator to an arena if it's from ArenaAllocator.allocator().
    fn handleMkAllocator(state: State, index: usize, args: []const tag.Src, fqn: []const u8) !void {
        const results = state.results;
        const refinements = state.refinements;
        const ctx = state.ctx;

        // Get the allocator refinement that was created by Inst.call via typeToRefinement
        const alloc_idx = results[index].refinement orelse return;
        const alloc_ref = refinements.at(alloc_idx);
        if (alloc_ref.* != .allocator) return;

        // Initialize memory_safety on the allocator (return value lives on stack)
        paintSpatialMemory(refinements, alloc_idx, .{ .stack = .{ .trace = ctx.captureTrace(), .root_gid = null } });

        // Check if this is ArenaAllocator.allocator() - need to link to arena
        if (!gates.isArenaAllocator(fqn)) return;

        // ArenaAllocator.allocator() has signature: allocator(self: *ArenaAllocator) -> Allocator
        // args[0] is the arena pointer (self parameter)
        if (args.len < 1) return;

        // Get the arena pointer's refinement GID
        const arena_ptr_gid: Gid = switch (args[0]) {
            .inst => |inst| results[inst].refinement orelse return,
            .interned => |interned| refinements.getGlobal(interned.ip_idx) orelse return,
            .fnptr => return,
        };

        // Follow the pointer to get the arena struct (pointee)
        const ptr_ref = refinements.at(arena_ptr_gid);
        if (ptr_ref.* != .pointer) return;
        const arena_struct_gid = ptr_ref.pointer.info.to;

        // Store the arena STRUCT GID (pointee).
        // At deinit time, we match by type_id since valueCopy creates new GIDs.
        alloc_ref.allocator.arena_gid = arena_struct_gid;
    }
};

// =========================================================================
// Validation
// =========================================================================

const debug = core.debug_mode;

/// Validates that memory_safety is correctly set on refinements.
/// - MUST EXIST: .scalar, .pointer, .optional, .errorunion, .recursive, .struct, .union, .fnptr, .allocator
/// - NO ANALYTE: .void, .noreturn, .unimplemented
pub fn testValid(refinement: Refinements.Refinement, idx: usize) void {
    if (!debug) return;

    switch (refinement) {
        .scalar => |s| {
            if (s.analyte.memory_safety == null) {
                std.debug.print("TESTVALID FAIL: scalar at idx={d} - memory_safety is null\n", .{idx});
                core.dumpStackTrace(@returnAddress());
                std.debug.panic("memory_safety must be set on scalar (idx={d})", .{idx});
            }
        },
        .pointer => |p| {
            if (p.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on pointer (idx={d})", .{idx});
        },
        .pointer_union => |p| {
            if (p.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on pointer union (idx={d})", .{idx});
        },
        .fnptr => |f| {
            if (f.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on fnptr (idx={d})", .{idx});
        },
        .allocator => |a| {
            if (a.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on allocator (idx={d})", .{idx});
        },
        .hashmap => |h| {
            if (h.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on hashmap (idx={d})", .{idx});
        },
        // Container types - no undefined_safety on themselves, just check memory_safety exists
        inline .optional, .errorunion, .recursive, .@"struct", .@"union" => |data, t| {
            if (data.analyte.memory_safety == null) std.debug.panic("memory_safety must be set on {s} (idx={d})", .{ @tagName(t), idx });
        },
        // NO ANALYTE - trivial types
        .void, .noreturn, .unimplemented => {},
    }
}
