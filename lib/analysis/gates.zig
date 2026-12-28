//! FQN Pattern Matching Gates
//!
//! Shared helper functions for matching stdlib function FQNs in runtime call filters.
//! Used by analysis modules (memory_safety, undefined_safety, etc.) to determine
//! which calls to intercept.

const std = @import("std");

// =========================================================================
// Allocator Operations
// =========================================================================

/// Match mem.Allocator.create calls
pub fn isAllocatorCreate(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.create") != null;
}

/// Match mem.Allocator.destroy calls
pub fn isAllocatorDestroy(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.destroy") != null;
}

/// Match mem.Allocator.alloc, allocSentinel, dupe, dupeSentinel calls (but NOT alignedAlloc)
pub fn isAllocatorAlloc(fqn: []const u8) bool {
    if (std.mem.indexOf(u8, fqn, "mem.Allocator.alignedAlloc") != null) return false;
    return std.mem.indexOf(u8, fqn, "mem.Allocator.alloc") != null or
        std.mem.indexOf(u8, fqn, "mem.Allocator.dupe") != null;
}

/// Match mem.Allocator.free calls
pub fn isAllocatorFree(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.free") != null;
}

/// Match mem.Allocator.alignedAlloc calls
pub fn isAllocatorAlignedAlloc(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.alignedAlloc") != null;
}

/// Match mem.Allocator.resize calls
pub fn isAllocatorResize(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.resize") != null;
}

/// Match mem.Allocator.realloc calls
pub fn isAllocatorRealloc(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.realloc") != null;
}

/// Match mem.Allocator.remap calls
pub fn isAllocatorRemap(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.Allocator.remap") != null;
}

/// Match std.mem.asBytes calls.
pub fn isMemAsBytes(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "mem.asBytes") != null;
}

/// Whether `fqn` is one of `names` in the namespace `prefix`.
fn isIn(fqn: []const u8, prefix: []const u8, names: []const []const u8) bool {
    if (!std.mem.startsWith(u8, fqn, prefix)) return false;
    for (names) |name| {
        if (std.mem.eql(u8, fqn[prefix.len..], name)) return true;
    }
    return false;
}

/// Match std.process.Args.iterate and the initialization of its iterator. The variants that take an
/// allocator return an error union, so they are analyzed like any other function.
pub fn isProcessArgsInit(fqn: []const u8) bool {
    return isIn(fqn, "process.Args.", &.{ "iterate", "Iterator.init", "Iterator.Posix.init" });
}

/// Match std.process.Args.Iterator skip helpers.
pub fn isProcessArgsSkip(fqn: []const u8) bool {
    return isIn(fqn, "process.Args.Iterator.", &.{ "skip", "Posix.skip", "Windows.skip", "Wasi.skip" });
}

/// Match std.process.Args.Iterator next helpers.
pub fn isProcessArgsNext(fqn: []const u8) bool {
    return isIn(fqn, "process.Args.Iterator.", &.{ "next", "Posix.next", "Windows.next", "Wasi.next" });
}

/// Match the declarations of std.hash_map.HashMapUnmanaged, which is an alias of `Custom`.
/// Anchored at the start, because std.array_hash_map has a `Custom` too.
fn isUnmanagedHashMap(fqn: []const u8) bool {
    return std.mem.startsWith(u8, fqn, "hash_map.Custom(") or
        std.mem.startsWith(u8, fqn, "std.hash_map.Custom(");
}

/// Match std.hash_map.HashMapUnmanaged.getIndex.
pub fn isHashMapGetIndex(fqn: []const u8) bool {
    return isUnmanagedHashMap(fqn) and
        std.mem.endsWith(u8, fqn, ".getIndex");
}

/// Match std.hash_map.HashMapUnmanaged.keys/values pointer accessors.
pub fn isHashMapKeysOrValues(fqn: []const u8) bool {
    return isUnmanagedHashMap(fqn) and
        (std.mem.endsWith(u8, fqn, ".keys") or std.mem.endsWith(u8, fqn, ".values"));
}

/// Match managed or unmanaged HashMap valueIterator.
pub fn isHashMapValueIterator(fqn: []const u8) bool {
    const is_hashmap = std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null or
        isUnmanagedHashMap(fqn);
    return is_hashmap and std.mem.endsWith(u8, fqn, ".valueIterator");
}

pub fn isHashMapIterator(fqn: []const u8) bool {
    const is_hashmap = std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null or
        isUnmanagedHashMap(fqn);
    return is_hashmap and std.mem.endsWith(u8, fqn, ".iterator");
}

pub fn isHashMapIteratorNext(fqn: []const u8) bool {
    return isUnmanagedHashMap(fqn) and
        std.mem.indexOf(u8, fqn, ".Iterator.next") != null;
}

pub fn isHashMapFieldIteratorNext(fqn: []const u8) bool {
    return isUnmanagedHashMap(fqn) and
        std.mem.indexOf(u8, fqn, ".FieldIterator(") != null and
        std.mem.endsWith(u8, fqn, ".next");
}

/// Match std.hash_map.HashMapUnmanaged.Metadata predicate helpers.
pub fn isHashMapMetadataPredicate(fqn: []const u8) bool {
    if (!isUnmanagedHashMap(fqn)) return false;
    if (std.mem.indexOf(u8, fqn, ".Metadata.") == null) return false;
    return std.mem.endsWith(u8, fqn, ".isUsed") or
        std.mem.endsWith(u8, fqn, ".isFree") or
        std.mem.endsWith(u8, fqn, ".isTombstone");
}

/// Match std.hash_map.HashMapUnmanaged.Metadata mutating helpers.
pub fn isHashMapMetadataMutator(fqn: []const u8) bool {
    if (!isUnmanagedHashMap(fqn)) return false;
    if (std.mem.indexOf(u8, fqn, ".Metadata.") == null) return false;
    return std.mem.endsWith(u8, fqn, ".fill") or
        std.mem.endsWith(u8, fqn, ".remove");
}

/// Match std.hash_map.HashMapUnmanaged mutators whose bodies rely on internal
/// storage invariants that ordinary AIR does not expose cleanly.
pub fn isHashMapStorageMutator(fqn: []const u8) bool {
    const is_unmanaged = isUnmanagedHashMap(fqn);
    const is_managed = std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null;
    if (!is_unmanaged and !is_managed) return false;
    if (is_managed and std.mem.endsWith(u8, fqn, ".put")) return true;
    return std.mem.endsWith(u8, fqn, ".putAssumeCapacityNoClobberContext") or
        std.mem.endsWith(u8, fqn, ".getOrPutAssumeCapacityAdapted");
}

pub fn isHashMapManagedPut(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".put");
}

pub fn isHashMapInit(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".init");
}

pub fn isHashMapGetPtr(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".getPtr");
}

pub fn isHashMapGet(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".get");
}

pub fn isHashMapContains(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".contains");
}

pub fn isHashMapManagedDeinit(fqn: []const u8) bool {
    return (std.mem.indexOf(u8, fqn, "hash_map.HashMap(") != null or
        std.mem.indexOf(u8, fqn, "std.hash_map.HashMap(") != null) and
        std.mem.endsWith(u8, fqn, ".deinit");
}

test "managed HashMap put matches storage mutator gate" {
    const fqn = "hash_map.HashMap(u32,example.Value,hash_map.AutoContext(u32),80).put";
    try std.testing.expect(isHashMapManagedPut(fqn));
    try std.testing.expect(isHashMapStorageMutator(fqn));
    try std.testing.expect(isHashMapContains(
        "hash_map.HashMap([]const u8,example.Value,hash_map.StringContext,80).contains",
    ));
}

test "HashMapUnmanaged gates match its name in std, but not the array hash map" {
    const args = "(u32,u32,hash_map.AutoContext(u32),80)";
    try std.testing.expect(isHashMapGetIndex("hash_map.Custom" ++ args ++ ".getIndex"));
    try std.testing.expect(isHashMapIterator("hash_map.Custom" ++ args ++ ".iterator"));
    try std.testing.expect(isHashMapMetadataPredicate("hash_map.Custom" ++ args ++ ".Metadata.isUsed"));
    try std.testing.expect(!isHashMapGetIndex("array_hash_map.Custom" ++ args ++ ".getIndex"));
    try std.testing.expect(!isHashMapIterator("array_hash_map.Custom" ++ args ++ ".iterator"));
}

/// Match std.hash_map.HashMapUnmanaged.deallocate.
pub fn isHashMapDeallocate(fqn: []const u8) bool {
    return isUnmanagedHashMap(fqn) and
        std.mem.endsWith(u8, fqn, ".deallocate");
}

// =========================================================================
// Arena Operations
// =========================================================================

/// Match ArenaAllocator.init calls
pub fn isArenaInit(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.init") != null;
}

/// Match ArenaAllocator.deinit calls
pub fn isArenaDeinit(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.deinit") != null;
}

/// Match GeneralPurposeAllocator/DebugAllocator.deinit calls
/// GPA wraps DebugAllocator internally, so the FQN is:
/// heap.debug_allocator.DebugAllocator(.{...}).deinit
pub fn isGpaDeinit(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "DebugAllocator(") != null and
        std.mem.indexOf(u8, fqn, ").deinit") != null;
}

/// Match ArenaAllocator.allocator calls (returns std.mem.Allocator)
pub fn isArenaAllocator(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "ArenaAllocator.allocator") != null;
}

// =========================================================================
// File Descriptor Operations: syscalls
//
// std.posix only wraps a few syscalls. The others are called directly: std.posix.system is
// std.os.linux, or std.c in programs that link libc, whose functions are named "(extern)<name>".
// =========================================================================

/// Whether `fqn` is a C function, whose code CLR doesn't see.
pub fn isExtern(fqn: []const u8) bool {
    return std.mem.startsWith(u8, fqn, "(extern)");
}

/// Whether `fqn` is a syscall that returns a plain integer instead of an error union.
pub fn isRawSyscall(fqn: []const u8) bool {
    return std.mem.startsWith(u8, fqn, "os.linux.") or std.mem.startsWith(u8, fqn, "(extern)");
}

fn isSyscall(fqn: []const u8, names: []const []const u8) bool {
    return isIn(fqn, "posix.", names) or isIn(fqn, "std.posix.", names) or
        isIn(fqn, "os.linux.", names) or isIn(fqn, "(extern)", names);
}

/// Match open calls (but NOT openat)
pub fn isPosixOpen(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "open", "openZ" });
}

pub fn isPosixOpenat(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "openat", "openatZ" });
}

/// Match close calls, including the helper that std.Io.Threaded has for them
pub fn isPosixClose(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"close"}) or isIn(fqn, "Io.Threaded.", &.{"closeFd"});
}

pub fn isPosixSocket(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"socket"});
}

pub fn isPosixAccept(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "accept", "accept4" });
}

/// Match the pipe calls that fill in an array of descriptors that they get a pointer to
pub fn isPosixPipe(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "pipe", "pipe2" });
}

/// Match the pipe call that returns an array of descriptors
pub fn isIoThreadedPipe(fqn: []const u8) bool {
    return isIn(fqn, "Io.Threaded.", &.{"pipe2"});
}

/// Match dup calls (but NOT dup2)
pub fn isPosixDup(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"dup"});
}

/// Match the dup calls that replace a descriptor
pub fn isPosixDup2(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "dup2", "dup3" }) or isIn(fqn, "Io.Threaded.", &.{"dup2"});
}

pub fn isPosixEpollCreate(fqn: []const u8) bool {
    return isSyscall(fqn, &.{ "epoll_create", "epoll_create1" });
}

pub fn isPosixRead(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"read"});
}

pub fn isPosixWrite(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"write"});
}

pub fn isPosixPread(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"pread"});
}

pub fn isPosixPwrite(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"pwrite"});
}

pub fn isPosixFlock(fqn: []const u8) bool {
    return isSyscall(fqn, &.{"flock"});
}

/// Match std.os.linux.errno, which gets the error out of the result of a syscall
pub fn isLinuxErrno(fqn: []const u8) bool {
    return isIn(fqn, "os.linux.", &.{"errno"});
}

// =========================================================================
// File Descriptor Operations: std.Io
//
// The functions that call the Io implementation directly. Others, like openFileAbsolute, are
// built on these and don't need to be known.
// =========================================================================

/// Match calls that return a new Io.File or Io.Dir
pub fn isIoFileOpen(fqn: []const u8) bool {
    return isIn(fqn, "Io.Dir.", &.{ "openFile", "createFile", "openDir", "createDirPathOpen" });
}

/// Match calls that return a new Io.net.Socket, or a Stream or Server that has one
pub fn isIoSocketOpen(fqn: []const u8) bool {
    return isIn(fqn, "Io.net.", &.{
        "IpAddress.bind",
        "IpAddress.listen",
        "IpAddress.connect",
        "UnixAddress.listen",
        "UnixAddress.connect",
        "Server.accept",
    });
}

/// Match calls that close their first argument. Io.net.Server.deinit does it with Socket.close.
pub fn isIoClose(fqn: []const u8) bool {
    return isIn(fqn, "Io.", &.{ "File.close", "Dir.close", "net.Socket.close", "net.Stream.close" });
}

/// Reads that fill the buffer, or the list of buffers, in their third argument
pub fn isIoFileRead(fqn: []const u8) bool {
    return isIn(fqn, "Io.File.", &.{ "readStreaming", "readPositional", "readPositionalAll" });
}

/// Match calls that need their first argument, a file, directory or socket, to be open
pub fn isIoUse(fqn: []const u8) bool {
    return isIoFileOpen(fqn) or isIn(fqn, "Io.File.", &.{
        "stat",            "sync",              "isTty",              "length",
        "setLength",       "setPermissions",    "setOwner",           "setTimestamps",
        "readStreaming",   "readPositional",    "readPositionalAll",  "writePositional",
        "writeStreaming",  "writeStreamingAll", "writePositionalAll", "reader",
        "readerStreaming", "writer",            "writerStreaming",    "lock",
        "tryLock",         "unlock",            "downgradeLock",      "realPath",
    }) or isIn(fqn, "Io.Dir.", &.{
        "access",    "stat",     "statFile", "createDir", "deleteFile",
        "deleteDir", "iterate",  "walk",     "readFile",  "readFileAlloc",
        "writeFile", "realPath",
    }) or isIn(fqn, "Io.net.", &.{
        "Server.accept",         "Stream.read", "Stream.shutdown", "Stream.reader",
        "Stream.writer",         "Socket.send", "Socket.sendMany", "Socket.receive",
        "Socket.receiveTimeout",
    });
}

// =========================================================================
// Formatter Functions
// =========================================================================

/// Match fmt.format calls
pub fn isFmtFormat(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "fmt.format") != null;
}

/// Match fmt.bufPrint calls (but NOT bufPrintZ)
pub fn isFmtBufPrint(fqn: []const u8) bool {
    if (std.mem.indexOf(u8, fqn, "fmt.bufPrintZ") != null) return false;
    return std.mem.indexOf(u8, fqn, "fmt.bufPrint") != null;
}

/// Match fmt.bufPrintZ calls
pub fn isFmtBufPrintZ(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "fmt.bufPrintZ") != null;
}

/// Match fmt.count calls
pub fn isFmtCount(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "fmt.count") != null;
}

/// Match log.scoped calls (std.log.scoped(...).debug/info/warn/err)
pub fn isLogScoped(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "log.scoped") != null;
}

/// Match log.default calls (std.log.default.debug/info/warn/err)
pub fn isLogDefault(fqn: []const u8) bool {
    return std.mem.indexOf(u8, fqn, "log.default") != null;
}

/// Check if FQN matches any formatter function
pub fn isFormatter(fqn: []const u8) bool {
    return isFmtFormat(fqn) or
        isFmtBufPrint(fqn) or
        isFmtBufPrintZ(fqn) or
        isFmtCount(fqn) or
        isLogScoped(fqn) or
        isLogDefault(fqn);
}
