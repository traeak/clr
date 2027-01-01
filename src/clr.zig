const std = @import("std");
const compiler = @import("compiler");
const counted_loops = @import("counted_loops.zig");
const Zcu = compiler.Zcu;
const Air = compiler.Air;
const InternPool = compiler.InternPool;
const Tag = Air.Inst.Tag;
const Data = Air.Inst.Data;
const codegen = compiler.codegen;
const link = compiler.link;
const air = codegen.importBackend(.stage2_air);
const VTable = air.VTable;
const Mir = air.Mir;
const debug = @import("debug.zig");

const c_anyopaque_t = ?[*]u8;
const c_anyopaque_const_t = ?[*]const u8;

// VTable must be `undefined` and initialized at runtime in init().
// Compile-time initialization would create function pointers that don't
// survive DLL relocation. See allocator.zig for full explanation.
var vtable: VTable = undefined;

const clr_allocator = @import("allocator.zig");
const clr_codegen = @import("codegen.zig");
const tree_shaker = @import("tree_shaker.zig");

pub const CallTarget = struct {
    index: u32,
    arity: u32,
    fqn: []const u8 = "",
};

/// Key for field name lookup: {type_id, field_index}
pub const FieldKey = struct {
    type_id: u32,
    field_index: u32,

    /// Hash context for AutoHashMap - XOR the two field hashes
    pub const HashContext = struct {
        pub fn hash(_: HashContext, key: FieldKey) u64 {
            return std.hash.Wyhash.hash(0, std.mem.asBytes(&key.type_id)) ^
                std.hash.Wyhash.hash(0, std.mem.asBytes(&key.field_index));
        }

        pub fn eql(_: HashContext, a: FieldKey, b: FieldKey) bool {
            return a.type_id == b.type_id and a.field_index == b.field_index;
        }
    };
};

/// Mapping from {type_id, field_index} to name_id
pub const FieldMap = struct { FieldKey, u32 };

/// Hash map type for field mappings
pub const FieldHashMap = std.HashMapUnmanaged(FieldKey, u32, FieldKey.HashContext, std.hash_map.default_max_load_percentage);

/// Tuple that represents a InternPool index / name pairing.
pub const NameMap = struct { u32, []const u8 };

/// Per-function context for code generation.
/// Aggregates commonly-passed parameters to reduce function signatures.
pub const FnInfo = struct {
    arena: std.mem.Allocator,
    name_map: *std.AutoHashMapUnmanaged(u32, []const u8),
    field_map: *FieldHashMap,
    ip: *const InternPool,
    tags: []const Tag,
    data: []const Data,
    extra: []const u32,
    param_names: []const []const u8,
    /// Root module name for filtering user code from stdlib
    root_name: []const u8 = "",
    /// Accumulated call targets (direct calls + function pointer references)
    call_targets: *std.ArrayListUnmanaged(CallTarget) = undefined,
    /// Loops that the runtime runs exactly, and the values of their counters
    counted: counted_loops.Result = .{},
    /// The blocks that a jump can leave before their end, see `findOpenBlocks` in codegen.zig
    open_blocks: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// Knows the sizes of types. Null in unit tests.
    zcu: ?*const Zcu = null,
    /// Constant slices of globals that the current instruction uses, and whose elements have to be
    /// merged before. Null in unit tests.
    merged_slices: ?*std.ArrayListUnmanaged(u32) = null,
    /// Also refer to variables of C code as globals, see linkExternAddresses
    with_extern: bool = false,
};

pub const FuncMir = struct {
    func_index: u32,
    owner_nav: u32,
    text: []const u8,
    call_targets: []const CallTarget,
    entrypoint: bool = false,
    name_mappings: []const NameMap,
    field_mappings: []const FieldMap,
    /// Return type string for entrypoints (e.g., ".{ .id = null, .ty = .{ .scalar = .{} } }")
    /// Used to initialize the return slot with proper type structure
    return_type: ?[]const u8 = null,
    /// Type strings of an entrypoint's parameters, used to create the values it is called with
    param_types: []const []const u8 = &.{},
};

// Collection of MIR structs
var mir_list: std.ArrayListUnmanaged(*const FuncMir) = .empty;

/// Source location for a global variable
pub const SourceLoc = struct {
    file: []const u8 = "",
    line: u32 = 0,
    column: u32 = 0,
};

/// Child relationship info for global variables - mirrors GlobalDef.ChildInfo, except for `indirect`:
/// global_targets links pointers instead, when all globals are known.
pub const ChildInfo = union(enum) {
    scalar: void,
    null: void, // optional that starts out null
    struct_fields: []const ?u32, // IP indices for struct field globals
    union_field: struct {
        active_field_index: ?usize, // which field is active (null if whole union undefined)
        num_fields: usize, // total number of fields
        field_value_ip_idx: ?u32, // IP index for field value, null if undefined
    },
};

/// Information about a global variable for tracking
pub const GlobalInfo = struct {
    ip_idx: u32,
    type_str: []const u8, // Pre-formatted type string (wrapped in .undefined if global is undefined)
    type_id: ?u32 = null, // Type ID for struct/union globals (used for field name lookup)
    loc: ?SourceLoc = null,
    children: ChildInfo = .{ .scalar = {} },
    /// The index of the type, if the program can change the global
    variable_type: ?u32 = null,
};

/// A step from a value to a part of it - mirrors Refinements.PartStep
pub const PartStep = union(enum) {
    field: usize,
    element: usize,
};

/// A constant address in a global, such as `&slots[3]`.
pub const GlobalPart = struct {
    nav_idx: u32,
    /// How to get to the part, or to the array if this is a slice
    path: []const PartStep,
    slice: ?Slice = null,

    pub const Slice = struct {
        first: u64,
        /// Null for a many-pointer
        len: ?u64,
        array_len: u64,
    };
};

/// Registry of global variables encountered during codegen.
/// Maps ip_idx to GlobalInfo to avoid duplicates.
var global_registry: std.AutoHashMapUnmanaged(u32, GlobalInfo) = .empty;

/// Maps nav_idx to ip_idx for looking up parent struct globals from field pointers.
var nav_to_ip: std.AutoHashMapUnmanaged(u32, u32) = .empty;

/// What updateNav reported about each global, by nav index. Functions refer to a global by the
/// InternPool index of a pointer to it, which isn't known here, so applyNavGlobals joins the two.
var nav_globals: std.AutoHashMapUnmanaged(u32, GlobalInfo) = .empty;

/// Maps the ip_idx of each pointer that refers to a whole global to the nav_idx of that global.
var ip_to_nav: std.AutoHashMapUnmanaged(u32, u32) = .empty;

/// Constant addresses in variables of C code, by InternPool index, with the nav_idx of the variable. Only programs
/// with exported functions use them, see registerExternVariables.
var extern_addresses: std.AutoArrayHashMapUnmanaged(u32, u32) = .empty;

/// Constant addresses in globals, by InternPool index. applyNavGlobals adds other pointers to a whole
/// global to these, and `global_part_roots` gets the global_registry key of each one's global.
var global_parts: std.AutoArrayHashMapUnmanaged(u32, GlobalPart) = .empty;
var global_part_roots: std.AutoHashMapUnmanaged(u32, u32) = .empty;

/// What globals that hold a pointer or slice start with, by the nav index of the global.
/// applyNavGlobals puts those that can be linked in `linked_targets`.
var global_targets: std.AutoArrayHashMapUnmanaged(u32, GlobalTarget) = .empty;
var linked_targets: std.ArrayListUnmanaged(LinkedTarget) = .empty;

const GlobalTarget = struct {
    /// A key of global_parts
    ip_idx: u32,
    /// It is a slice whose elements can't be told apart, see FnInfo.merged_slices
    merge: bool,
};

pub const LinkedTarget = struct { root: u32, ip_idx: u32, merge: bool };

/// The same for pointers inside of globals, by the nav index of the global.
var nested_targets: std.AutoArrayHashMapUnmanaged(u32, std.ArrayListUnmanaged(NestedTarget)) = .empty;
var linked_nested: std.ArrayListUnmanaged(LinkedNested) = .empty;

pub const NestedTarget = struct {
    path: []const PartStep,
    /// A key of global_parts, or null for a constant or something else that isn't tracked
    ip_idx: ?u32,
    /// Like GlobalTarget.merge
    merge: bool,
};

pub const LinkedNested = struct { root: u32, targets: []const NestedTarget };

/// Which optionals inside of globals start as null, by the nav index of the global.
var nested_optionals: std.AutoArrayHashMapUnmanaged(u32, std.ArrayListUnmanaged(NestedOptional)) = .empty;
var linked_optionals: std.ArrayListUnmanaged(LinkedOptionals) = .empty;

/// Mirrors Refinements.NestedOptional
pub const NestedOptional = struct { path: []const PartStep, depth: usize = 0, is_null: bool };

pub const LinkedOptionals = struct { root: u32, loc: SourceLoc, optionals: []const NestedOptional };

/// Functions are generated on several threads, in any order relative to updateNav. Protects the
/// tables above. Flush runs after all of them, so it doesn't need the lock.
var globals_lock: clr_allocator.SpinLock = .{};

/// Forget all globals.
pub fn resetGlobals() void {
    global_registry = .empty;
    nav_to_ip = .empty;
    nav_globals = .empty;
    ip_to_nav = .empty;
    field_addresses = .empty;
    extern_addresses = .empty;
    global_parts = .empty;
    global_part_roots = .empty;
    global_targets = .empty;
    linked_targets = .empty;
    nested_targets = .empty;
    linked_nested = .empty;
    nested_optionals = .empty;
    linked_optionals = .empty;
    globals_lock = .{};
}

/// Record what updateNav knows about a global, such as its initial value.
pub fn registerNavGlobal(nav_idx: u32, info: GlobalInfo) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    nav_globals.put(clr_allocator.allocator(), nav_idx, info) catch @panic("out of memory");
}

/// Complete the globals that functions refer to with what updateNav reported about them.
/// A global that no function refers to is left out: nothing in the analyzer could look it up.
pub fn applyNavGlobals() void {
    var it = ip_to_nav.iterator();
    while (it.next()) |entry| {
        // Only user globals are reported, but functions also refer to allocators in the standard library
        const from_nav = nav_globals.get(entry.value_ptr.*) orelse continue;
        const ip_idx = entry.key_ptr.*;
        var global = from_nav;
        global.ip_idx = ip_idx;
        if (from_nav.children != .union_field) {
            // Keep the fields and pointer targets that were found in functions
            if (global_registry.get(ip_idx)) |existing| {
                if (existing.children != .scalar) global.children = existing.children;
            }
        }
        global_registry.put(clr_allocator.allocator(), ip_idx, global) catch @panic("out of memory");
    }
    linkGlobalParts();
}

/// Record a constant address in a variable of C code.
pub fn registerExternAddress(ip_idx: u32, nav_idx: u32) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    extern_addresses.put(clr_allocator.allocator(), ip_idx, nav_idx) catch @panic("out of memory");
}

/// Record a constant address in a global. The path has to stay valid until the analyzer is written.
pub fn registerGlobalPart(ip_idx: u32, part: GlobalPart) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    global_parts.put(clr_allocator.allocator(), ip_idx, part) catch @panic("out of memory");
}

/// Record that a global starts as a pointer to a part that was registered with registerGlobalPart.
pub fn registerGlobalTarget(nav_idx: u32, ip_idx: u32, merge: bool) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    global_targets.put(clr_allocator.allocator(), nav_idx, .{ .ip_idx = ip_idx, .merge = merge }) catch @panic("out of memory");
}

/// Record what a pointer inside of a global starts as.
pub fn registerNestedTarget(nav_idx: u32, target: NestedTarget) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    const allocator = clr_allocator.allocator();
    const targets = nested_targets.getOrPutValue(allocator, nav_idx, .empty) catch @panic("out of memory");
    targets.value_ptr.append(allocator, target) catch @panic("out of memory");
}

/// Record whether an optional inside of a global starts as null.
pub fn registerNestedOptional(nav_idx: u32, optional: NestedOptional) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    const allocator = clr_allocator.allocator();
    const optionals = nested_optionals.getOrPutValue(allocator, nav_idx, .empty) catch @panic("out of memory");
    optionals.value_ptr.append(allocator, optional) catch @panic("out of memory");
}

/// The global that a constant address leads to, if it was registered with registerGlobalPart.
pub fn globalOfPart(ip_idx: u32) ?u32 {
    return (global_parts.get(ip_idx) orelse return null).nav_idx;
}

/// The nav indices of all globals that functions refer to.
pub fn usedGlobals(allocator: std.mem.Allocator) std.AutoArrayHashMapUnmanaged(u32, void) {
    var used: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    var it = ip_to_nav.valueIterator();
    while (it.next()) |nav_idx| {
        if (!nav_globals.contains(nav_idx.*)) continue; // an allocator in the standard library
        used.put(allocator, nav_idx.*, {}) catch @panic("out of memory");
    }
    for (global_parts.values()) |part| used.put(allocator, part.nav_idx, {}) catch @panic("out of memory");
    return used;
}

/// Stands for the address of a global that is only used in parts, so the InternPool may not have one.
/// No InternPool or nav index uses the highest bit.
pub fn unusedGlobalId(nav_idx: u32) u32 {
    return nav_idx | (1 << 31);
}

/// Find the global that each part belongs to.
fn linkGlobalParts() void {
    const allocator = clr_allocator.allocator();
    // Different pointers to the same global, e.g. with a const type, have to refer to the same value
    var roots: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    var it = ip_to_nav.iterator();
    while (it.next()) |entry| {
        const ip_idx = entry.key_ptr.*;
        if (!nav_globals.contains(entry.value_ptr.*)) continue; // an allocator in the standard library
        if (!global_registry.contains(ip_idx)) continue; // has no known value
        const root = roots.getOrPut(allocator, entry.value_ptr.*) catch @panic("out of memory");
        if (!root.found_existing or isBetterRoot(ip_idx, root.value_ptr.*)) root.value_ptr.* = ip_idx;
    }
    it = ip_to_nav.iterator();
    while (it.next()) |entry| {
        const root = roots.get(entry.value_ptr.*) orelse continue; // skipped above
        if (entry.key_ptr.* == root or !global_registry.contains(entry.key_ptr.*)) continue;
        global_parts.put(allocator, entry.key_ptr.*, .{ .nav_idx = entry.value_ptr.*, .path = &.{} }) catch @panic("out of memory");
    }

    // The struct only knows one address of each field
    for (field_addresses.keys(), field_addresses.values()) |ip_idx, address| {
        const root = roots.get(address.nav_idx) orelse continue; // not a global of the program
        const children = global_registry.get(root).?.children;
        if (children == .struct_fields and children.struct_fields[address.field_index] == ip_idx) continue;
        const path = allocator.dupe(PartStep, &.{.{ .field = address.field_index }}) catch @panic("out of memory");
        global_parts.put(allocator, ip_idx, .{ .nav_idx = address.nav_idx, .path = path }) catch @panic("out of memory");
    }

    for (global_parts.keys(), global_parts.values()) |ip_idx, part| {
        const root = roots.getOrPut(allocator, part.nav_idx) catch @panic("out of memory");
        if (!root.found_existing) {
            var global = nav_globals.get(part.nav_idx) orelse {
                // A global that is declared elsewhere, so updateNav didn't report a value
                _ = roots.remove(part.nav_idx);
                continue;
            };
            global.ip_idx = unusedGlobalId(part.nav_idx);
            global_registry.put(allocator, global.ip_idx, global) catch @panic("out of memory");
            root.value_ptr.* = global.ip_idx;
        }
        global_part_roots.put(allocator, ip_idx, root.value_ptr.*) catch @panic("out of memory");
    }

    // Analyses follow pointers, so a circle would never end. A pointer that would close one refers to a
    // value of its own.
    var links: GlobalLinks = .empty;
    for (global_targets.keys(), global_targets.values()) |nav_idx, target| {
        const root = roots.get(nav_idx) orelse continue; // no function can reach it
        if (!linkGlobals(&links, nav_idx, target.ip_idx)) continue;
        linked_targets.append(allocator, .{ .root = root, .ip_idx = target.ip_idx, .merge = target.merge }) catch @panic("out of memory");
    }
    for (nested_targets.keys(), nested_targets.values()) |nav_idx, targets| {
        const root = roots.get(nav_idx) orelse continue; // no function can reach it
        var is_linked = false;
        for (targets.items) |*target| {
            const ip_idx = target.ip_idx orelse continue; // it is a constant
            if (linkGlobals(&links, nav_idx, ip_idx)) {
                is_linked = true;
            } else {
                target.* = .{ .path = target.path, .ip_idx = null, .merge = false };
            }
        }
        if (is_linked) linked_nested.append(allocator, .{ .root = root, .targets = targets.items }) catch @panic("out of memory");
    }
    for (nested_optionals.keys(), nested_optionals.values()) |nav_idx, optionals| {
        const root = roots.get(nav_idx) orelse continue; // no function can reach it
        const loc = nav_globals.get(nav_idx).?.loc.?; // updateNav always sets one
        linked_optionals.append(allocator, .{ .root = root, .loc = loc, .optionals = optionals.items }) catch @panic("out of memory");
    }
}

/// The globals that each global points to
const GlobalLinks = std.AutoHashMapUnmanaged(u32, std.ArrayListUnmanaged(u32));

/// Add a link from a global to the one that a registered part is in. False if that isn't possible.
fn linkGlobals(links: *GlobalLinks, nav_idx: u32, ip_idx: u32) bool {
    const allocator = clr_allocator.allocator();
    if (!global_part_roots.contains(ip_idx)) return false; // declared elsewhere, so it has no value
    const target_nav = global_parts.get(ip_idx).?.nav_idx;

    var reached: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    defer reached.deinit(allocator);
    reached.put(allocator, target_nav, {}) catch @panic("out of memory");
    var i: usize = 0;
    while (i < reached.count()) : (i += 1) { // the loop adds more
        const reached_nav = reached.keys()[i];
        if (reached_nav == nav_idx) return false; // a circle
        const targets = links.get(reached_nav) orelse continue; // has no pointers
        for (targets.items) |next| reached.put(allocator, next, {}) catch @panic("out of memory");
    }

    const targets = links.getOrPutValue(allocator, nav_idx, .empty) catch @panic("out of memory");
    if (std.mem.indexOfScalar(u32, targets.value_ptr.items, target_nav) == null) {
        targets.value_ptr.append(allocator, target_nav) catch @panic("out of memory");
    }
    return true;
}

/// The pointer that fields are linked to is the best one. Otherwise any will do.
fn isBetterRoot(ip_idx: u32, other: u32) bool {
    const has_fields = global_registry.get(ip_idx).?.children == .struct_fields;
    const other_has_fields = global_registry.get(other).?.children == .struct_fields;
    return if (has_fields == other_has_fields) ip_idx < other else has_fields;
}

pub const LinkedPart = struct { ip_idx: u32, root: u32, part: GlobalPart };

/// The parts that applyNavGlobals linked.
pub fn linkedGlobalParts(allocator: std.mem.Allocator) []const LinkedPart {
    var parts: std.ArrayListUnmanaged(LinkedPart) = .empty;
    for (global_parts.keys(), global_parts.values()) |ip_idx, part| {
        const root = global_part_roots.get(ip_idx) orelse continue; // declared elsewhere, see linkGlobalParts
        if (root == ip_idx) continue; // the pointer that the global was registered with
        parts.append(allocator, .{ .ip_idx = ip_idx, .root = root, .part = part }) catch @panic("out of memory");
    }
    return parts.items;
}

/// The globals that the program can change, without the addresses that lead to the same one.
pub fn linkedVariables(allocator: std.mem.Allocator) []const GlobalInfo {
    var variables: std.ArrayListUnmanaged(GlobalInfo) = .empty;
    var it = global_registry.valueIterator();
    while (it.next()) |global| {
        if (global.variable_type == null) continue; // it is constant
        if (global_part_roots.get(global.ip_idx)) |root| if (root != global.ip_idx) continue; // listed as the root
        variables.append(allocator, global.*) catch @panic("out of memory");
    }
    return variables.items;
}

/// The initial targets of global pointers that applyNavGlobals linked.
pub fn linkedGlobalTargets() []const LinkedTarget {
    return linked_targets.items;
}

/// The initial targets of pointers inside of globals, if applyNavGlobals linked at least one of them.
pub fn linkedNestedTargets() []const LinkedNested {
    return linked_nested.items;
}

/// How the optionals inside of globals start. Only for globals that a function can reach.
pub fn linkedNestedOptionals() []const LinkedOptionals {
    return linked_optionals.items;
}

/// Register a global variable. Returns the ip_idx for reference.
/// type_id is required for struct/union globals (used for field name lookup).
pub fn registerGlobal(ip_idx: u32, type_str: []const u8, type_id: ?u32, children: ChildInfo) u32 {
    globals_lock.lock();
    defer globals_lock.unlock();
    return registerGlobalLocked(ip_idx, type_str, type_id, children);
}

fn registerGlobalLocked(ip_idx: u32, type_str: []const u8, type_id: ?u32, children: ChildInfo) u32 {
    if (global_registry.get(ip_idx) == null) {
        global_registry.put(clr_allocator.allocator(), ip_idx, .{
            .ip_idx = ip_idx,
            .type_str = type_str,
            .type_id = type_id,
            .children = children,
        }) catch {};
    }
    return ip_idx;
}

/// Register a global with nav→ip mapping for parent struct lookup.
pub fn registerGlobalWithNav(ip_idx: u32, nav_idx: u32, type_str: []const u8, type_id: ?u32, children: ChildInfo) u32 {
    globals_lock.lock();
    defer globals_lock.unlock();
    putNavAlias(ip_idx, nav_idx);
    return registerGlobalLocked(ip_idx, type_str, type_id, children);
}

/// Remember which InternPool pointer value codegen emitted for a nav global.
/// applyNavGlobals uses this to write accurate global metadata under the same
/// ip_idx that generated load/store instructions reference.
pub fn registerGlobalNavAlias(ip_idx: u32, nav_idx: u32) void {
    globals_lock.lock();
    defer globals_lock.unlock();
    putNavAlias(ip_idx, nav_idx);
}

fn putNavAlias(ip_idx: u32, nav_idx: u32) void {
    nav_to_ip.put(clr_allocator.allocator(), nav_idx, ip_idx) catch @panic("out of memory");
    ip_to_nav.put(clr_allocator.allocator(), ip_idx, nav_idx) catch @panic("out of memory");
}

/// The addresses of fields of globals. A field can have several, e.g. one with a const type.
var field_addresses: std.AutoArrayHashMapUnmanaged(u32, FieldAddress) = .empty;

const FieldAddress = struct { nav_idx: u32, field_index: usize };

/// Register a struct field pointer and update the parent struct's struct_fields.
/// nav_idx is the nav of the parent struct, field_index is which field, field_ip_idx is this field pointer's IP index.
pub fn registerFieldPointer(nav_idx: u32, field_index: usize, num_fields: usize, field_ip_idx: u32, field_type_str: []const u8) void {
    globals_lock.lock();
    defer globals_lock.unlock();

    // Register the field pointer itself (no type_id needed for field pointers)
    _ = registerGlobalLocked(field_ip_idx, field_type_str, null, .{ .scalar = {} });
    field_addresses.put(clr_allocator.allocator(), field_ip_idx, .{ .nav_idx = nav_idx, .field_index = field_index }) catch @panic("out of memory");

    // Find the parent struct by nav_idx
    const parent_ip_idx = nav_to_ip.get(nav_idx) orelse return;
    const parent = global_registry.getPtr(parent_ip_idx) orelse return;

    // Get or create the struct_fields array
    const struct_fields: []?u32 = switch (parent.children) {
        .struct_fields => |existing| @constCast(existing),
        else => blk: {
            // First field pointer for this struct - allocate the array
            const fields = clr_allocator.allocator().alloc(?u32, num_fields) catch return;
            @memset(fields, null);
            parent.children = .{ .struct_fields = fields };
            break :blk fields;
        },
    };

    // Update the field at this index
    if (field_index < struct_fields.len) {
        struct_fields[field_index] = field_ip_idx;
    }
}

/// Get all registered globals as an iterator
pub fn getGlobalsIterator() std.AutoHashMapUnmanaged(u32, GlobalInfo).ValueIterator {
    return global_registry.valueIterator();
}

/// Get the number of registered globals
pub fn getGlobalsCount() usize {
    return global_registry.count();
}

/// Update location info for all registered globals that don't have it yet.
/// Called after generateFunction with access to Zcu.
/// Note: IP indices are pointers; we extract nav from base_addr to get location.
pub fn updateGlobalLocations(zcu: *Zcu) void {
    const ip = &zcu.intern_pool;
    globals_lock.lock();
    defer globals_lock.unlock();
    var it = global_registry.iterator();
    while (it.next()) |entry| {
        // Skip if already has location
        if (entry.value_ptr.loc != null) continue;

        const ip_idx: InternPool.Index = @enumFromInt(entry.key_ptr.*);

        // Get the pointer key to extract the nav
        const ptr_key = ip.indexToKey(ip_idx);
        if (ptr_key != .ptr) continue;
        const ptr = ptr_key.ptr;
        if (ptr.base_addr != .nav) continue;
        const nav_idx = ptr.base_addr.nav;

        // Get source location info from the nav
        const inst_info = ip.getNav(nav_idx).srcInst(ip).resolveFull(ip) orelse continue;
        const file_idx = inst_info.file;
        const file = zcu.fileByIndex(file_idx);
        const zir = file.zir orelse continue;
        const decl = zir.getDeclaration(inst_info.inst);

        // Get file path and dupe to persistent allocator
        const file_path = clr_allocator.allocator().dupe(u8, file.path.sub_path) catch continue;

        entry.value_ptr.loc = .{
            .file = file_path,
            // Add 1 to convert from 0-indexed to 1-indexed (consistent with dbg_stmt handling)
            .line = decl.src_line + 1,
            .column = decl.src_column + 1,
        };
    }
}

export fn init(avt: *const clr_allocator.AllocatorVTable) ?*const u8 {
    clr_allocator.init(avt);
    mir_list = .empty;
    resetGlobals();
    clr_codegen.init();
    vtable = .{
        .deinit = null,
        .mir_deinit = mirDeinit,
        .generate = generate,
        .link = .{
            .deinit = linkDeinit,
            .updateFunc = updateFunc,
            .updateNav = updateNav,
            .updateLineNumber = updateLineNumber,
            .flush = flush,
            .updateExports = updateExports,
        },
    };
    return @ptrCast(&vtable);
}

fn mirDeinit(_: c_anyopaque_t) callconv(.c) void {}

/// Extract parameter names from ZIR for a function
fn extractParamNames(_: *const Zcu, ip: *const InternPool, func: InternPool.Key.Func, file_scope: *Zcu.File) []const []const u8 {
    const zir = file_scope.zir orelse return &.{};
    const zir_inst = func.zir_body_inst.resolve(ip) orelse return &.{};

    // Get the param body (list of param ZIR instructions)
    const param_body = zir.getParamBody(zir_inst);
    if (param_body.len == 0) return &.{};

    // Allocate array for names
    const names = clr_allocator.allocator().alloc([]const u8, param_body.len) catch return &.{};

    for (param_body, 0..) |param_inst, i| {
        if (zir.getParamName(param_inst)) |name_str| {
            names[i] = zir.nullTerminatedString(name_str);
        } else {
            names[i] = "";
        }
    }

    return names;
}

fn generate(_: c_anyopaque_t, pt_ptr: c_anyopaque_const_t, func_index: u32, air_ptr: c_anyopaque_const_t, _: c_anyopaque_const_t) callconv(.c) c_anyopaque_const_t {
    const pt: *const Zcu.PerThread = @ptrCast(@alignCast(pt_ptr));
    const func_air: *const Air = @ptrCast(@alignCast(air_ptr));

    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(@enumFromInt(func_index));
    const nav = ip.getNav(func.owner_nav);
    const fqn = nav.fqn.toSlice(ip);

    // Check if this function will be intercepted at runtime
    // If so, generate a stub instead of full AIR processing
    if (clr_codegen.shouldIntercept(fqn)) {
        const stub = clr_codegen.generateInterceptedStub(func_index, fqn);
        const mir = clr_allocator.allocator().create(FuncMir) catch return null;
        mir.* = .{
            .func_index = func_index,
            .owner_nav = @intFromEnum(func.owner_nav),
            .text = stub,
            .call_targets = &.{}, // No calls from stub
            .entrypoint = false,
            .name_mappings = &.{},
            .field_mappings = &.{},
            .return_type = null,
        };
        return @ptrCast(mir);
    }

    // Get root module name for entrypoint detection
    const root_name = zcu.root_mod.fully_qualified_name;

    // Check if this is the main function (entrypoint)
    var expected_main: [256]u8 = undefined;
    const expected_main_slice = std.fmt.bufPrint(&expected_main, "{s}.main", .{root_name}) catch return null;
    const is_entrypoint = std.mem.eql(u8, fqn, expected_main_slice);

    // Get instruction tags, data, and extra from AIR
    const tags = func_air.instructions.items(.tag);
    const data = func_air.instructions.items(.data);
    const extra = func_air.extra.items;

    // Get file scope first (this doesn't crash even for stdlib)
    const file_scope = zcu.navFileScope(func.owner_nav);

    // Check if ZIR is available for source line extraction
    // Stdlib functions may not have ZIR loaded (unloaded to save memory or never loaded for builtins)
    const base_line: u32 = if (file_scope.zir != null)
        zcu.navSrcLine(func.owner_nav)
    else
        0; // Fallback: no source line available for stdlib

    // Use sub_path directly to avoid toAbsolute crash in Release mode
    const file_path = file_scope.path.sub_path;

    // Extract parameter names from ZIR (extractParamNames handles null ZIR internally)
    const param_names = extractParamNames(zcu, ip, func, file_scope);

    // Per-function arena for temporary allocations during code generation
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    // Create per-function name map (no global state - avoids race conditions)
    var name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;

    // Create per-function field map for {type_id, field_index} -> name_id
    var field_map: FieldHashMap = .empty;

    // Create per-function call targets list (accumulated during generation)
    var call_targets_list: std.ArrayListUnmanaged(CallTarget) = .empty;

    var merged_slices: std.ArrayListUnmanaged(u32) = .empty;

    // Create FnInfo struct to pass to generateFunction
    var info = FnInfo{
        .arena = arena.allocator(),
        .name_map = &name_map,
        .field_map = &field_map,
        .ip = ip,
        .tags = tags,
        .data = data,
        .extra = extra,
        .param_names = param_names,
        .root_name = root_name,
        .call_targets = &call_targets_list,
        .zcu = zcu,
        .merged_slices = &merged_slices,
    };

    // Generate Zig source for this function
    const text = clr_codegen.generateFunction(func_index, fqn, &info, base_line, file_path);

    // Update location info for any globals that were registered during codegen
    updateGlobalLocations(zcu);

    // The caller of an entrypoint isn't analyzed, so its parameters are created from their types.
    // This registers names, so it comes before the maps are converted.
    const param_types: []const []const u8 = if (is_entrypoint) blk: {
        const type_strs = clr_codegen.extractFunctionParamTypes(&name_map, &field_map, arena.allocator(), ip, @enumFromInt(func_index));
        const result = clr_allocator.allocator().alloc([]const u8, type_strs.len) catch @panic("out of memory");
        for (result, type_strs) |*copy, type_str| {
            copy.* = clr_allocator.allocator().dupe(u8, type_str) catch @panic("out of memory");
        }
        break :blk result;
    } else &.{};

    // Convert hash maps to slices for storage on FuncMir
    const name_mappings = convertNameMapToSlice(&name_map);
    const field_mappings = convertFieldMapToSlice(&field_map);

    // Get accumulated call targets (populated during generation)
    const call_targets = call_targets_list.toOwnedSlice(clr_allocator.allocator()) catch &.{};

    // Extract return type for entrypoints (to initialize return slot with proper type)
    const return_type: ?[]const u8 = if (is_entrypoint) blk: {
        const ret_type_str = clr_codegen.extractFunctionReturnType(&name_map, &field_map, arena.allocator(), ip, @enumFromInt(func_index));
        // Dupe to persistent allocator since arena will be freed
        break :blk clr_allocator.allocator().dupe(u8, ret_type_str) catch null;
    } else null;

    const mir = clr_allocator.allocator().create(FuncMir) catch return null;
    mir.* = .{
        .func_index = func_index,
        .owner_nav = @intFromEnum(func.owner_nav),
        .text = text,
        .call_targets = call_targets,
        .entrypoint = is_entrypoint,
        .name_mappings = name_mappings,
        .field_mappings = field_mappings,
        .return_type = return_type,
        .param_types = param_types,
    };
    return @ptrCast(mir);
}

fn convertNameMapToSlice(map: *std.AutoHashMapUnmanaged(u32, []const u8)) []const NameMap {
    const allocator = clr_allocator.allocator();
    const result = allocator.alloc(NameMap, map.count()) catch return &.{};
    var i: usize = 0;
    var it = map.iterator();
    while (it.next()) |entry| {
        // Dupe the string to persistent allocator since arena will be freed
        const name_copy = allocator.dupe(u8, entry.value_ptr.*) catch continue;
        result[i] = .{ entry.key_ptr.*, name_copy };
        i += 1;
    }
    return result;
}

fn convertFieldMapToSlice(map: *FieldHashMap) []const FieldMap {
    const allocator = clr_allocator.allocator();
    const result = allocator.alloc(FieldMap, map.count()) catch return &.{};
    var i: usize = 0;
    var it = map.iterator();
    while (it.next()) |entry| {
        result[i] = .{ entry.key_ptr.*, entry.value_ptr.* };
        i += 1;
    }
    return result;
}

fn linkDeinit(_: c_anyopaque_t) callconv(.c) void {}

fn updateFunc(_: c_anyopaque_t, _: c_anyopaque_const_t, _: u32, mir_ptr: c_anyopaque_t) callconv(.c) void {
    const ptr = mir_ptr orelse return;
    // mir_ptr points to a Mir struct, extract .result to get our FuncMir
    const mir_wrapper: *const Mir = @ptrCast(@alignCast(ptr));
    const func_mir_ptr = mir_wrapper.result orelse return;
    const mir: *const FuncMir = @ptrCast(@alignCast(func_mir_ptr));
    mir_list.append(clr_allocator.allocator(), mir) catch return;
}

fn updateNav(_: c_anyopaque_t, pt_ptr: c_anyopaque_const_t, nav_index_raw: u32) callconv(.c) void {
    const pt: *const Zcu.PerThread = @ptrCast(@alignCast(pt_ptr));
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const nav_index: InternPool.Nav.Index = @enumFromInt(nav_index_raw);
    const nav = ip.getNav(nav_index);

    // Only process navs whose value is resolved, not just their type
    const resolved = nav.resolved orelse return;
    if (resolved.value == .none) return;

    // Skip functions - we only want global variables
    const type_tag = ip.zigTypeTag(resolved.type);
    if (type_tag == .@"fn") return;

    // Skip non-user globals (stdlib, compiler_rt, etc)
    if (!clr_codegen.isUserGlobal(zcu, ip, nav_index, "")) return;

    // Create arena for type string generation
    var arena = clr_allocator.newArena();
    defer arena.deinit();

    // Get the type of this global
    const nav_type = resolved.type;

    // For a variable, the resolved value is its initializer
    const init_val = resolved.value;

    // Check if value is undefined or null
    const init_key = ip.indexToKey(init_val);
    const is_undefined = init_key == .undef;
    const is_null = switch (init_key) {
        .opt => |opt| opt.val == .none,
        else => false,
    };

    // Generate type string (with per-field undefined tracking for struct aggregates)
    const type_str = clr_codegen.typeToStringForGlobalWithInit(arena.allocator(), ip, nav_type, init_val);

    // Wrap in .undefined if the global is undefined, or .null if it's a null optional
    // For .null, we need the INNER type (not the optional wrapper) since .null implies optional
    const final_type_str = if (is_undefined)
        clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .undefined = .{{ .to = &{s} }} }}", .{type_str}, null)
    else if (is_null) blk: {
        // Extract the child type from the optional
        const type_key = ip.indexToKey(nav_type);
        const inner_type = if (type_key == .opt_type) type_key.opt_type else nav_type;
        const inner_type_str = clr_codegen.typeToStringForGlobal(arena.allocator(), ip, inner_type);
        break :blk clr_allocator.allocPrint(clr_allocator.allocator(), ".{{ .null = .{{ .to = &{s} }} }}", .{inner_type_str}, null);
    } else clr_allocator.allocator().dupe(u8, type_str) catch return;

    // Detect union type and extract active field info
    const children: ChildInfo = blk: {
        const type_key = ip.indexToKey(nav_type);
        if (type_key != .union_type) break :blk .{ .scalar = {} };

        // Get the number of fields in this union
        const loaded_union = ip.loadUnionType(nav_type);
        const num_fields = loaded_union.field_types.len;

        // If undefined, no active field
        if (is_undefined) break :blk .{ .union_field = .{ .active_field_index = null, .num_fields = num_fields, .field_value_ip_idx = null } };

        // Extract active field index from union init value
        if (init_key == .un) {
            const un = init_key.un;
            // Get the tag to find the active field index
            if (un.tag != .none) {
                const tag_key = ip.indexToKey(un.tag);
                if (tag_key == .enum_tag) {
                    // The int field is an Index that holds the integer tag value
                    const int_key = ip.indexToKey(tag_key.enum_tag.int);
                    if (int_key == .int) {
                        // Extract the field index from the integer value
                        const field_index: usize = @intCast(int_key.int.storage.u64);
                        // Check if field value is undefined
                        const field_val_key = ip.indexToKey(un.val);
                        const field_value_ip_idx: ?u32 = if (field_val_key == .undef) null else @intFromEnum(un.val);
                        break :blk .{ .union_field = .{ .active_field_index = field_index, .num_fields = num_fields, .field_value_ip_idx = field_value_ip_idx } };
                    }
                }
            }
        }

        // Union type but couldn't determine active field
        break :blk .{ .union_field = .{ .active_field_index = null, .num_fields = num_fields, .field_value_ip_idx = null } };
    };

    // Get source location info
    var file_path: []const u8 = "";
    var line: u32 = 0;
    var column: u32 = 0;
    if (nav.srcInst(ip).resolveFull(ip)) |inst_info| {
        const file_idx = inst_info.file;
        const file = zcu.fileByIndex(file_idx);
        if (file.zir) |zir| {
            const decl = zir.getDeclaration(inst_info.inst);
            file_path = clr_allocator.allocator().dupe(u8, file.path.sub_path) catch "";
            line = decl.src_line + 1;
            column = decl.src_column + 1;
        }
    }

    // Extract type_id for struct/union types
    const type_id: ?u32 = blk: {
        const type_key = ip.indexToKey(nav_type);
        if (type_key == .struct_type or type_key == .union_type) {
            break :blk @intFromEnum(nav_type);
        }
        break :blk null;
    };

    registerNavGlobal(nav_index_raw, .{
        .ip_idx = undefined, // set by applyNavGlobals
        .type_str = final_type_str,
        .type_id = type_id,
        .loc = .{ .file = file_path, .line = line, .column = column },
        .children = children,
        .variable_type = if (resolved.@"const") null else @intFromEnum(nav_type),
    });
}

fn updateLineNumber(_: c_anyopaque_t, _: c_anyopaque_const_t, _: u32, _: u32) callconv(.c) void {}

/// A function that C code can call
pub const ExportedFunction = struct {
    func_index: u32,
    name: []const u8,
    file: []const u8,
    line: u32,
    return_type: []const u8,
    param_types: []const []const u8,
};

/// Register the variables of C code that functions use. updateNav doesn't report them, because they have no value.
/// Only exported functions are checked with any value in them.
fn registerExternVariables(zcu: *Zcu) void {
    const allocator = clr_allocator.allocator();
    const ip = &zcu.intern_pool;
    for (extern_addresses.values()) |nav_idx| {
        if (nav_globals.contains(nav_idx)) continue; // has several addresses
        const nav = ip.getNav(@enumFromInt(nav_idx));
        const resolved = nav.resolved.?; // it was when the address was registered
        const key = ip.indexToKey(resolved.type);
        if (key == .opaque_type) continue; // has no value that Zig code can use
        const file = zcu.navFileScope(@enumFromInt(nav_idx));
        registerNavGlobal(nav_idx, .{
            .ip_idx = undefined, // set by applyNavGlobals
            .type_str = clr_codegen.typeToStringForGlobal(allocator, ip, resolved.type),
            .type_id = if (key == .struct_type or key == .union_type) @intFromEnum(resolved.type) else null,
            .loc = .{
                .file = file.path.sub_path,
                .line = if (file.zir != null) zcu.navSrcLine(@enumFromInt(nav_idx)) + 1 else 0,
                .column = 1,
            },
            .children = if (key == .union_type) .{ .union_field = .{
                .active_field_index = null,
                .num_fields = ip.loadUnionType(resolved.type).field_types.len,
                .field_value_ip_idx = null,
            } } else .{ .scalar = {} },
            .variable_type = @intFromEnum(resolved.type),
        });
    }
    clr_codegen.linkExternAddresses(zcu, extern_addresses.keys());
}

/// The functions that the program exports, in the order of their index. Leaves out those of the standard library,
/// like the C `main` that starts a program.
fn findExportedFunctions(zcu: *Zcu, name_map: *std.AutoHashMapUnmanaged(u32, []const u8), field_map: *FieldHashMap, main_index: ?u32) []ExportedFunction {
    const allocator = clr_allocator.allocator();
    const ip = &zcu.intern_pool;
    var result: std.ArrayListUnmanaged(ExportedFunction) = .empty;
    var seen: std.AutoHashMapUnmanaged(u32, void) = .empty; // a function can have several names
    for (zcu.all_exports.items, 0..) |item, i| {
        if (std.mem.indexOfScalar(Zcu.Export.Index, zcu.free_exports.items, @enumFromInt(i)) != null) continue; // isn't used
        if (item.exported != .nav) continue; // a constant
        const value = (ip.getNav(item.exported.nav).resolved orelse continue).value; // compile error
        if (value == .none or ip.indexToKey(value) != .func) continue; // a variable
        const func_index: u32 = @intFromEnum(value);
        if (func_index == main_index) continue; // is checked as `main`
        const nav_index = ip.indexToKey(value).func.owner_nav;
        const file = zcu.navFileScope(nav_index);
        if (file.mod == zcu.std_mod) continue;
        for (mir_list.items) |mir| {
            if (mir.func_index == func_index) break;
        } else continue; // has no body here, e.g. an external function that is exported again
        if ((seen.getOrPut(allocator, func_index) catch @panic("out of memory")).found_existing) continue;
        result.append(allocator, .{
            .func_index = func_index,
            .name = ip.getNav(nav_index).fqn.toSlice(ip),
            .file = file.path.sub_path,
            .line = if (file.zir != null) zcu.navSrcLine(nav_index) + 1 else 0,
            .return_type = clr_codegen.extractFunctionReturnType(name_map, field_map, allocator, ip, value),
            .param_types = clr_codegen.extractFunctionParamTypes(name_map, field_map, allocator, ip, value),
        }) catch @panic("out of memory");
    }
    std.mem.sortUnstable(ExportedFunction, result.items, {}, struct {
        fn lessThan(_: void, a: ExportedFunction, b: ExportedFunction) bool {
            return a.func_index < b.func_index;
        }
    }.lessThan);
    return result.items;
}

/// Writes the output file with direct system calls. `std.Io` can't be used here: its functions are
/// called through a table that belongs to the compiler, and Zig's calling convention is only
/// guaranteed to match when both were built by the same backend.
const OutputFile = struct {
    handle: std.os.linux.fd_t,
    pos: u64 = 0,

    fn writeAll(self: *OutputFile, bytes: []const u8) void {
        const linux = std.os.linux;
        var rest = bytes;
        while (rest.len > 0) {
            const rc = linux.pwrite(self.handle, rest.ptr, rest.len, @intCast(self.pos));
            switch (linux.errno(rc)) {
                .SUCCESS => {
                    if (rc == 0) @panic("unable to write the analyzer: no progress");
                    self.pos += rc;
                    rest = rest[rc..];
                },
                .INTR => {},
                else => @panic("unable to write the analyzer"),
            }
        }
    }

    /// Drop whatever a previous, longer output left behind.
    fn finish(self: *OutputFile) void {
        const linux = std.os.linux;
        while (true) switch (linux.errno(linux.ftruncate(self.handle, @intCast(self.pos)))) {
            .SUCCESS => return,
            .INTR => {},
            else => @panic("unable to truncate the analyzer"),
        };
    }
};

fn flush(lf_ptr: c_anyopaque_t, _: c_anyopaque_const_t, _: u32, _: c_anyopaque_const_t) callconv(.c) void {
    const lf: *link.File = @ptrCast(@alignCast(lf_ptr));
    const lf_file = lf.file orelse return;
    var file: OutputFile = .{ .handle = lf_file.handle };

    // Find entrypoint first
    var entrypoint_index: ?u32 = null;
    var entrypoint_return_type: ?[]const u8 = null;
    var entrypoint_param_types: []const []const u8 = &.{};
    for (mir_list.items) |mir| {
        if (mir.entrypoint) {
            entrypoint_index = mir.func_index;
            entrypoint_return_type = mir.return_type;
            entrypoint_param_types = mir.param_types;
            break;
        }
    }

    // Define the types whose fields weren't known yet when the functions were generated
    const zcu: *Zcu = lf.comp.zcu orelse @panic("no Zig code to analyze");
    var combined_name_map: std.AutoHashMapUnmanaged(u32, []const u8) = .empty;
    var combined_field_map: FieldHashMap = .empty;
    const deferred_types = clr_codegen.emitDeferredTypes(&combined_name_map, &combined_field_map, &zcu.intern_pool);
    const exported = findExportedFunctions(zcu, &combined_name_map, &combined_field_map, entrypoint_index);

    // Tree shake to find reachable functions
    var roots: std.ArrayListUnmanaged(u32) = .empty;
    if (entrypoint_index) |idx| roots.append(clr_allocator.allocator(), idx) catch @panic("out of memory");
    for (exported) |function| roots.append(clr_allocator.allocator(), function.func_index) catch @panic("out of memory");
    const reachable = tree_shaker.shake(mir_list.items, roots.items);

    // Combine name_mappings from reachable functions into one map
    for (mir_list.items) |mir| {
        if (!reachable.contains(mir.func_index)) continue;
        for (mir.name_mappings) |mapping| {
            combined_name_map.put(clr_allocator.allocator(), mapping[0], mapping[1]) catch continue;
        }
    }

    // Combine field_mappings from reachable functions into one map
    for (mir_list.items) |mir| {
        if (!reachable.contains(mir.func_index)) continue;
        for (mir.field_mappings) |mapping| {
            combined_field_map.put(clr_allocator.allocator(), mapping[0], mapping[1]) catch continue;
        }
    }

    // Write all reachable function stubs
    var texts: std.ArrayListUnmanaged([]const u8) = .empty;
    texts.append(clr_allocator.allocator(), deferred_types) catch @panic("out of memory");
    for (mir_list.items) |mir| {
        if (!reachable.contains(mir.func_index)) continue;
        texts.append(clr_allocator.allocator(), mir.text) catch @panic("out of memory");
        file.writeAll(mir.text);
        file.writeAll("\n");
    }

    // Generate stubs for missing call targets
    const missing = tree_shaker.collectMissingTargets(mir_list.items, reachable);
    var it = missing.iterator();
    while (it.next()) |entry| {
        const target = entry.value_ptr.*;
        const stub = clr_codegen.generateStub(entry.key_ptr.*, target.arity, target.fqn);
        file.writeAll(stub);
        file.writeAll("\n");
    }

    file.writeAll(deferred_types);

    if (roots.items.len > 0) {
        if (exported.len > 0) registerExternVariables(zcu);
        clr_codegen.linkInitialValues(zcu);
        applyNavGlobals();
    }
    if (exported.len > 0) file.writeAll(clr_codegen.emitExported(
        exported,
        linkedVariables(clr_allocator.allocator()),
        entrypoint_index != null,
        texts.items,
        &combined_name_map,
        &combined_field_map,
        &zcu.intern_pool,
    ));

    // Emit getName function with combined mappings from reachable functions
    const getName_text = clr_codegen.emitGetName(&combined_name_map);
    file.writeAll(getName_text);

    // Emit getFieldId function with combined field mappings from reachable functions
    const getFieldId_text = clr_codegen.emitGetFieldId(&combined_field_map);
    file.writeAll(getFieldId_text);

    // Write epilogue (imports and main function)
    if (exported.len > 0) {
        file.writeAll(clr_codegen.epilogueExported(entrypoint_index, entrypoint_return_type, entrypoint_param_types));
    } else if (entrypoint_index) |idx| {
        file.writeAll(clr_codegen.epilogue(idx, entrypoint_return_type, entrypoint_param_types));
    }

    file.finish();
}

fn updateExports(_: c_anyopaque_t, _: c_anyopaque_const_t, _: c_anyopaque_const_t, _: usize) callconv(.c) void {}
