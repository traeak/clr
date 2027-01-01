const std = @import("std");
pub const FnInterpreter = @import("lib.zig").FnInterpreter;

// =============================================================================
// Core types used across multiple modules.
// This file exists to break circular dependencies between tag.zig and Refinements.zig.
// =============================================================================

/// Global ID - unique identifier for entities, used for provenance tracking across function boundaries.
pub const Gid = u32;

/// Sentinel value for uninitialized GIDs. Any access to a refinement with this GID
/// indicates a bug where the refinement wasn't properly added via appendEntity.
pub const INVALID_GID: Gid = std.math.maxInt(Gid);

/// True when CLR itself is built in debug mode, which turns on the testValid checks.
/// Zig 0.17 renamed the enum value from Debug to debug, so compare by name.
pub const debug_mode = std.ascii.eqlIgnoreCase(@tagName(@import("builtin").mode), "debug");

/// Print the current stack trace, starting at the given return address.
pub fn dumpStackTrace(first_address: usize) void {
    if (@hasDecl(std.debug, "StackUnwindOptions")) {
        std.debug.dumpCurrentStackTrace(.{ .first_address = first_address });
    } else {
        std.debug.dumpCurrentStackTrace(first_address); // Zig 0.15
    }
}

/// Buffered file writer. Zig 0.16 moved files from std.fs to std.Io.
pub const FileWriter = if (@hasDecl(std.Io, "File")) std.Io.File.Writer else std.fs.File.Writer;

/// Allocator of the generated analyzers. It finds leaks and double frees of CLR itself. To see where they come from,
/// remove the setting: recording a stack trace for each allocation took a third of the time.
pub const DebugAllocator = std.heap.DebugAllocator(.{ .stack_trace_frames = 0 });

/// Writer the generated analyzers use to report on stdout. The caller must flush it.
pub fn stdoutWriter(buffer: []u8) FileWriter {
    if (@hasDecl(std.Io, "File")) {
        // Several processes can write to the same file, see exported.zig
        return std.Io.File.stdout().writerStreaming(std.Options.debug_io, buffer);
    } else {
        return std.fs.File.stdout().writer(buffer); // Zig 0.15
    }
}

test "stdoutWriter writes through the given buffer" {
    var buf: [16]u8 = undefined;
    var file_writer: FileWriter = stdoutWriter(&buf);
    // Not flushed: stdout belongs to the test runner.
    try file_writer.interface.writeAll("report");
    try std.testing.expectEqualStrings("report", file_writer.interface.buffered());
    try std.testing.expectEqual(@intFromPtr(&buf), @intFromPtr(file_writer.interface.buffered().ptr));
}

test "testValid checks are on in debug builds" {
    // Safety checks are also on in ReleaseSafe, where testValid stays off.
    if (!std.debug.runtime_safety) try std.testing.expect(!debug_mode);
    const mode = @tagName(@import("builtin").mode);
    const expected = std.mem.eql(u8, mode, "Debug") or std.mem.eql(u8, mode, "debug");
    try std.testing.expectEqual(expected, debug_mode);
}

/// Generic metadata struct for source locations, used by various analytes.
pub const Meta = struct {
    function: []const u8,
    file: []const u8,
    line: u32,
    column: ?u32 = null,

    pub fn print(self: @This(), writer: anytype, comptime prefix: []const u8, prefix_args: anytype) !void {
        var buf: [1024]u8 = undefined;
        // Handle empty function names (e.g., for globals) - omit "in <function>" entirely
        const func_part = if (self.function.len > 0) self.function else "";
        if (self.column) |column| {
            if (func_part.len > 0) {
                const fmt = comptime prefix ++ "{s} ({s}:{d}:{d})\n";
                const args = prefix_args ++ .{ func_part, self.file, self.line, column };
                const msg = std.fmt.bufPrint(&buf, fmt, args) catch return error.FormatError;
                try writer.writeAll(msg);
            } else {
                const fmt = comptime prefix ++ "({s}:{d}:{d})\n";
                const args = prefix_args ++ .{ self.file, self.line, column };
                const msg = std.fmt.bufPrint(&buf, fmt, args) catch return error.FormatError;
                try writer.writeAll(msg);
            }
        } else {
            if (func_part.len > 0) {
                const fmt = comptime prefix ++ "{s} ({s}:{d})\n";
                const args = prefix_args ++ .{ func_part, self.file, self.line };
                const msg = std.fmt.bufPrint(&buf, fmt, args) catch return error.FormatError;
                try writer.writeAll(msg);
            } else {
                const fmt = comptime prefix ++ "({s}:{d})\n";
                const args = prefix_args ++ .{ self.file, self.line };
                const msg = std.fmt.bufPrint(&buf, fmt, args) catch return error.FormatError;
                try writer.writeAll(msg);
            }
        }
    }
};

/// Name identifier for types and variables.
pub const Name = u32;

pub const Multiplicity = enum {
    // This GID strictly represents one item.
    single,
    // This GID strictly represents a collection of items.
    region,
};

pub const TypePayload = struct {
    multiplicity: Multiplicity = .single,
};

pub const PointerType = struct {
    to: *const Type,
    multiplicity: Multiplicity = .single,
    /// The type of a constant slice that is known to have no elements
    empty: bool = false,
};

pub const IndirectedType = struct {
    to: *const Type,
    multiplicity: Multiplicity = .single,
};

pub const AllocatorType = struct {
    type_id: Name,
    multiplicity: Multiplicity = .single,
};

pub const HashMapType = struct {
    type_id: Name,
    multiplicity: Multiplicity = .single,
};

/// Struct type descriptor with type_id for field name lookup.
pub const StructType = struct {
    type_id: u32, // InternPool index for getFieldId lookup
    fields: []const Type,
    multiplicity: Multiplicity = .single,
    is_packed: bool = false, // true for packed structs (read-modify-write initialization)
};

/// A short array whose elements are tracked one by one. Other arrays are their element type with
/// `.region` multiplicity.
pub const ArrayType = struct {
    len: usize,
    /// The array is longer than `len`, or its length isn't known. The last element stands for all
    /// that aren't tracked on their own.
    is_sample: bool = false,
    to: *const Type,
};

/// Union type descriptor with type_id for variant name lookup.
pub const UnionType = struct {
    type_id: u32, // InternPool index for getFieldId lookup
    variants: []const Type,
    multiplicity: Multiplicity = .single,
};

/// Type descriptor for AIR instructions. Propagates type information from
/// codegen into instruction parameters for analysis modules.
pub const Type = union(enum) {
    scalar: TypePayload, // simple value type (int, float, bool, etc.)
    pointer: PointerType, // pointer to inner type
    optional: IndirectedType, // optional wrapping inner type
    errorunion: IndirectedType, // error union with payload type
    null: IndirectedType, // signals setting optional to null; inner is the optional's payload type
    undefined: IndirectedType, // signals undefined value; inner is the actual type
    @"struct": *const StructType, // struct with type_id and field types
    @"union": *const UnionType, // union with type_id and variant types
    array: ArrayType, // short array with separately tracked elements
    allocator: AllocatorType, // pseudo-allocator, should always be pointed to, the allocator
    hashmap: HashMapType, // privileged stdlib HashMap with canonical storage identities
    // pointer represents the pointer to metadata + pointer to vtable.
    fnptr: TypePayload, // function pointer (choices stored in Src.fnptr)
    recursive: Name, // self-referential type placeholder (Name unused, set to 0)
    void: void, // void type
    unimplemented: void, // placeholder for unhandled types (will crash if accessed)
};

/// Source reference for instructions - indicates where a value comes from.
/// Used by store, br, ret_safe, load, and other tags that reference source values.
pub const Src = union(enum) {
    /// Runtime value from a result in the results table (index into results[])
    inst: usize,
    /// Interned value - look up in refinements.getGlobal() by ip_idx.
    /// If found, it's a tracked user global; if not, reify from embedded type.
    /// This unifies what was previously int_var (globals) and int_const (comptime constants).
    interned: Interned,
    /// Function pointer constant - array of possible target functions
    fnptr: []const FnInterpreter,
};

/// Interned value reference - combines IP index for lookup with type info for reification.
pub const Interned = struct {
    /// InternPool index of this value
    ip_idx: u32,
    /// Type info for reifying refinement if not found in global_map
    ty: Type,
    /// Active union field for comptime union values, if known.
    active_union_field: ?usize = null,
    /// An integer, or 0 or 1 for a boolean. Null for other constants and very large integers.
    value: ?i64 = null,
};

pub const IntType = struct {
    is_signed: bool,
    bits: u16,

    pub fn fits(self: IntType, value: i64) bool {
        if (!self.is_signed and value < 0) return false;
        const value_bits = self.bits - @intFromBool(self.is_signed);
        if (value_bits >= 63) return true;
        const limit = @as(i64, 1) << @intCast(value_bits);
        return value < limit and value >= -limit;
    }
};

/// Context for orphan detection - describes how/where an entity became unreachable.
/// Used by splatOrphaned to provide rich error messages.
pub const OrphanContext = union(enum) {
    /// Entity became unreachable during branch merge (if/else, switch, loop)
    branch_merge: struct {
        meta: Meta,
        branch_type: BranchType,
        base_len: usize,
    },
    /// Entity unreachable at end of function
    function_end: struct {
        function_name: []const u8,
        meta: Meta,
        in_main: bool,
    },
};

/// Type of branch that caused orphaning during merge
pub const BranchType = enum {
    cond_br, // if/else
    switch_br, // switch
    loop, // while/for loop
    loop_switch_br, // labeled switch with continue
};
