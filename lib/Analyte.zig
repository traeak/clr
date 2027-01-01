const std = @import("std");
const undefined_safety_analysis = @import("analysis/undefined_safety.zig");
const memory_safety_analysis = @import("analysis/memory_safety.zig");
const null_safety_analysis = @import("analysis/null_safety.zig");
const variant_safety_analysis = @import("analysis/variant_safety.zig");
const fieldparentptr_safety_analysis = @import("analysis/fieldparentptr_safety.zig");
const fd_safety_analysis = @import("analysis/fd_safety.zig");
const known_value_analysis = @import("analysis/known_value.zig");
const Context = @import("Context.zig");

const Analyte = @This();

/// Analyte holds the analysis state for a value.
/// Each analysis contributes its state type here.
undefined_safety: ?undefined_safety_analysis.UndefinedSafety = null,
memory_safety: ?memory_safety_analysis.MemorySafety = null,
null_safety: ?null_safety_analysis.NullSafety = null,
variant_safety: ?variant_safety_analysis.VariantSafety = null,
fieldparentptr_safety: ?fieldparentptr_safety_analysis.FieldParentPtrSafety = null,
fd_safety: ?fd_safety_analysis.FdSafety = null,
known_value: ?known_value_analysis.KnownValue = null,

/// enumerated list of modes.  These two MUST be kept in sync.
pub const Mode = enum { undefined_safety, memory_safety, null_safety, variant_safety, fieldparentptr_safety, fd_safety, known_value };
pub const analyses = .{
    undefined_safety_analysis.UndefinedSafety,
    memory_safety_analysis.MemorySafety,
    null_safety_analysis.NullSafety,
    variant_safety_analysis.VariantSafety,
    fieldparentptr_safety_analysis.FieldParentPtrSafety,
    fd_safety_analysis.FdSafety,
    known_value_analysis.KnownValue,
};

/// Initialize module-level state for all analyses.
pub fn initModules(allocator: std.mem.Allocator) !void {
    inline for (analyses) |Analysis| {
        try Analysis.initModule(allocator);
    }
}

/// Free module-level state for all analyses.
pub fn deinitModules() void {
    inline for (analyses) |Analysis| {
        Analysis.deinitModule();
    }
}

/// Run report-capable module-level final checks before cleanup.
pub fn finalizeModules(ctx: *Context, refinements: *@import("Refinements.zig")) !void {
    inline for (analyses) |Analysis| {
        if (@hasDecl(Analysis, "finalizeModule")) {
            try Analysis.finalizeModule(ctx, refinements);
        }
    }
}

/// Deep copy the analyte, calling .copy() on each analysis type.
pub fn copy(self: Analyte, allocator: std.mem.Allocator) error{OutOfMemory}!Analyte {
    var result: Analyte = .{};
    inline for (comptime std.meta.fieldNames(Analyte)) |field_name| {
        if (@field(self, field_name)) |value| {
            @field(result, field_name) = try value.copy(allocator);
        }
    }
    return result;
}

/// Whether a plain copy would share memory with the original. Then `copy` is needed.
pub fn ownsMemory(self: Analyte) bool {
    inline for (comptime std.meta.fieldNames(Analyte)) |field_name| {
        if (@field(self, field_name)) |value| {
            if (@hasDecl(@TypeOf(value), "deinit")) return true;
        }
    }
    return false;
}

/// Free allocated resources in analysis types (e.g., variant_safety.active_metas).
pub fn deinit(self: Analyte, allocator: std.mem.Allocator) void {
    inline for (comptime std.meta.fieldNames(Analyte)) |field_name| {
        if (@field(self, field_name)) |value| {
            if (@hasDecl(@TypeOf(value), "deinit")) {
                value.deinit(allocator);
            }
        }
    }
}

/// Hash the analyte state for memoization.
/// Calls .hash() on each analysis type that implements it.
pub fn hash(self: Analyte, hasher: *std.hash.Wyhash) void {
    inline for (comptime std.meta.fieldNames(Analyte)) |field_name| {
        if (@field(self, field_name)) |value| {
            hasher.update(&.{1}); // present
            if (@hasDecl(@TypeOf(value), "hash")) {
                value.hash(hasher);
            }
        } else {
            hasher.update(&.{0}); // absent
        }
    }
}

// =========================================================================
// Debug Formatting
// =========================================================================

/// Format undefined_safety state for debug output.
pub fn formatUndefined(self: Analyte) []const u8 {
    if (self.undefined_safety) |u| {
        return switch (u) {
            .undefined => "UNDEF",
            .defined => "defined",
            .inconsistent => "CONFLICT",
        };
    }
    return "null";
}

/// Format memory_safety state for debug output.
pub fn formatMemSafety(self: Analyte) []const u8 {
    if (self.memory_safety) |m| {
        return switch (m) {
            .allocated => |a| if (a.freed != null) "freed" else "allocated",
            .stack => "stack",
            .interned => "interned",
            .error_stub => "error_stub",
            .placeholder => "placeholder",
        };
    }
    return "null";
}
