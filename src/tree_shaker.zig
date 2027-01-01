const std = @import("std");
const clr_allocator = @import("allocator.zig");
const clr = @import("clr.zig");
const FuncMir = clr.FuncMir;
const CallTarget = clr.CallTarget;

pub const FuncSet = std.AutoHashMapUnmanaged(u32, void);

/// Build a set of all function indices reachable from the functions that the analysis starts with
pub fn shake(mir_list: []*const FuncMir, roots: []const u32) FuncSet {
    const allocator = clr_allocator.allocator();

    // Build lookup map: func_index -> FuncMir
    var func_map: std.AutoHashMapUnmanaged(u32, *const FuncMir) = .empty;
    for (mir_list) |mir| {
        func_map.put(allocator, mir.func_index, mir) catch continue;
    }

    // BFS from the roots
    var reachable: FuncSet = .empty;
    var queue: std.ArrayListUnmanaged(u32) = .empty;

    for (roots) |root| {
        queue.append(allocator, root) catch return reachable;
        reachable.put(allocator, root, {}) catch return reachable;
    }

    while (queue.items.len > 0) {
        const func_index = queue.orderedRemove(0);
        const mir = func_map.get(func_index) orelse continue;

        for (mir.call_targets) |target| {
            if (!reachable.contains(target.index)) {
                if (func_map.contains(target.index)) {
                    reachable.put(allocator, target.index, {}) catch continue;
                    queue.append(allocator, target.index) catch continue;
                }
            }
        }
    }

    return reachable;
}

/// Collect all missing call targets (called but not defined)
pub fn collectMissingTargets(mir_list: []*const FuncMir, reachable: FuncSet) std.AutoHashMapUnmanaged(u32, CallTarget) {
    const allocator = clr_allocator.allocator();

    // Map of missing func_index -> CallTarget (includes arity and fqn)
    var missing: std.AutoHashMapUnmanaged(u32, CallTarget) = .empty;

    for (mir_list) |mir| {
        if (!reachable.contains(mir.func_index)) continue;

        for (mir.call_targets) |target| {
            if (!reachable.contains(target.index)) {
                // This target is called but doesn't exist - record with its info
                missing.put(allocator, target.index, target) catch continue;
            }
        }
    }

    return missing;
}
