# CLR Limitations

This document tracks known limits in CLR's analyzer model. It should describe
current behavior, and only mention aspirational architecture in passing.

## Stdlib overrides

These are cases where stdlib code would look erroneous to CLR without
instrumented invariant facts.  In the case of user code that looked
like this you would use a declaration (unimplemented; see below) to 
override the CLR issue.  Stdlib is considered privileged and integral
part of the zig language.  For example, use of the allocator interface 
is considered required for memory safety tracking, and allocations
not using the stdlib (for example, with syscalls) are considered to
be untracked by CLR; idiomatic zig code SHOULD use the stdlib, so 
CLR should be considered a tool to push users to build idiomatic and
safe zig code.

Topics in this section should not necessarily be considered missing features
in CLR but rather informational content relating to how CLR overcomes
analysis challenges for core operations.

### Allocators and fd operations

CLR explicitly overrides stdlib's allocator and file descriptor functions as
part of its expected core safety operations. Mutexes may be added to this list in
the future.

### Stdlib HashMap Invariants

Managed `std.HashMap` values are represented by a privileged refinement with
canonical metadata and explicit `{ key, value }` entry references. The supported opaque boundary
currently covers `init`, `put`, `get`, `getPtr`, `contains`, `iterator`,
`Iterator.next`, `valueIterator`, `FieldIterator.next`, `keys`/`values`,
`getIndex`, `deinit`, and `deallocate`; selected unmanaged metadata helpers
(fill/remove mutators, `isUsed`/`isFree`/`isTombstone` predicates, and the
assume-capacity storage mutators) remain narrow overrides. This avoids depending
on HashMap's private struct layout and does not weaken general optional unwrap,
pointer arithmetic, packed metadata, or leak checking.

Branch merges retain the shared entry prefix once and import every entry added
on a reachable branch. Iterator and lookup views compose candidate entry values
as a multiple-source pointer where necessary. The model remains agnostic about
whether a map has custody of the pointed-to values; `deinit` frees its backing
storage only. Unlisted HashMap methods are unsupported until given focused
boundary tests.

Loops over a HashMap iterator run like any other loop, until the analysis state
repeats. The first `next()` yields all entries CLR knows about at once. Later calls
stand for entries not seen before, so memory the loop already freed is replaced by an
unfreed copy, and freeing each yielded value once is accepted. Memory freed before
the iterator was created, or shared by two pointer entries, is still reported.

Known gaps:

- If the loop frees an entry through another variable instead of the yielded value,
  a later pass yields an unfreed copy, so using that entry afterwards inside the loop
  is not reported.
- The exit where the first `next()` returns null is ignored when deciding whether the
  loop freed the map's entries. If entries were removed from the map before the loop,
  their leak is not reported. Other analyses still see the zero-iteration path.

Processing the payload of a known-empty HashMap destructively is rejected with
`InvalidReallocInput`: the nonexistent value is left as a placeholder. This
conservative rejection does not claim that an empty iterator yields an item.

This is a stdlib-specific override. User datastructures could eventually allow 
similar analysis of user datas through a declarative refinement/tag mechanism 
rather than hidden rules.

### Stdlib Byte Reinterpretation

`std.mem.asBytes` intentionally reinterprets a pointer to an object as a byte
view. Generic `bitcast` should continue to preserve the existing pointer shape,
but a call to the stdlib function is explicit evidence that byte indexing is
intended. CLR models `std.mem.asBytes` with a narrow stdlib override that creates
a raw-byte pointer view over the same underlying memory, without changing the
underlying object's multiplicity.

### Process Arguments

The parameter of `main` is treated as defined, interned data.
`std.process.Args.iterate` and its iterator helpers are treated as an opaque stdlib
boundary. CLR does not model the iterator's internal stdlib layout. Instead, the
args/init path produces an opaque scalar marked `.interned` (this is strictly 
not true, but it is a reasonable elision), and iterator operations such as `skip` 
and `next` only require the compiler-lowered self argument to exist.

## Current Active Gaps (planned to be addressed)

### Counted Loops

A loop that uses its counter to index a short array of pointers is run exactly: run 0
uses element 0, and the loop ends after the last run. The counter has to start at 0, be
raised by 1 at the end of every run, be changed nowhere else, and be compared with a
constant of at most 16. Every `for` over an array has this form. A loop over a longer array,
or over a whole heap slice with a runtime length, has three runs instead: for the first
element, the second, and all others (see "Per-Element Region Tracking"). If codegen can't
prove that a loop has one of these forms, the index stands for every element, so:

- Freeing the elements of a slice in a loop is reported as a double free if its length
  isn't known. It is known for a slice of a whole array, for `alloc` and for the first elements up to a constant, like `items[0..2]`, also in
  functions that take such a slice. It isn't known if the slice starts at another element,
  ends at a runtime index, or has a different length on some path.
- `while (i < items.len)` over a slice is reported as a double free as well. Use `for`.
- `for (items, 0..) |_, i| destroy(other[i])` is reported as a double free if both slices have
  a runtime length. Use `for (items, other)`, where Zig checks that they are equally long.
- `for (0..n) |i| items[i] = ...` over a heap slice is reported as an error, unless `n` is a
  constant of at most 16. Use `for (items)`.
- Writing to `items.len` makes the length unknown. If the pointer to `len` is kept, the
  slice is set again, and the length is then changed through the old pointer, CLR still
  uses the length from before, so a leak can be missed.
- After pointer arithmetic that doesn't start at element 0, like `items[1..2]`, CLR can't
  tell the elements apart anymore. A loop that frees them is reported as a double free.
  Freeing one of them without a loop counts as freeing all, so a leak of the others is
  missed. The same can happen if the slice is only loaded in a loop with a single run.
- A `while` loop with another start or step is reported as a double free as well.
- If a function contains inline assembly, its loops can be recognized in one compilation and not in the
  next. The compiler leaves a few bytes unset after the text of the assembly, and they can look like a
  use of the loop counter.

Nested counted loops multiply: three nested loops over 16 elements take about ten
seconds in a debug build of the analyzer.

An allocation that a local variable gets only in a branch or a loop isn't checked for
leaks at the end of the function, unless the variable is an optional or an element of such
an array. For example, `var p: *u8 = undefined; if (c) p = create();` isn't reported.

Leaks on the error path of `try` are missed.

Overwriting a pointer is reported as a leak even if something else still holds the old one,
like the array in `for (items) |item| last = item;`.

### Loop Control-Flow Coverage

Before changing loop semantics, add focused integration coverage for `while`
and `for` loops that exercise normal exhaustion, `else` clauses, and `break`.
The tests must verify that `else` runs after normal exhaustion and is bypassed
by `break` or another terminal body path.

### Declarations

In the future, we may implement a "declarative statement" that
sets the CLR-tracked state of a variable. These declarations should let user
code express facts such as preconditions, postconditions, and local refinement
assertions that CLR cannot infer from ordinary AIR alone.  Currently the 
mechanism for these statements is decided, but the scope or shape of these 
declarations has not been decided.

### Custodial Relationships

CLR does not yet fully model *custody* — a container taking ownership of
independently allocated values on behalf of the code that inserts them. The
stdlib HashMap records per-entry provenance, but deliberately does not infer
that insertion transfers deletion responsibility to the map. A map holding
independently managed pointer values therefore has tracked provenance without a
container-owned lifecycle policy.

The same limitation applies in principle to any container that takes custody of
distinct owned allocations. A full model needs per-entry (or multiple-source)
provenance so that inserting, retrieving, and destroying individual owned values
can be checked against the correct allocation root. This overlaps with the
multiple-source pointer gap below.

### Multiple-Source Pointers

A pointer that may have come from several sources after a branch is represented
as a `pointer_union` listing every candidate. Reads require every candidate to be
valid, and writes apply to all of them. `destroy` and `free` require every
candidate to be a live allocation of a matching allocator, so a stack-or-heap
pointer is rejected.

Known gaps:

- `free` accepts a slice that is a constant on some paths and an allocation on
  others. This is how a growable list starts (`items = &.{}`), and freeing an empty
  slice is a no-op. Lengths are not tracked, so a non-empty constant such as a
  string literal is accepted in the same position.
- `@fieldParentPtr` through a pointer union with one agreed field origin is not
  implemented and panics. Conflicting origins are reported.
- Whether memory was freed is not tied to which result a function returned. A
  function that frees only on success, called with an `errdefer` that frees on
  error, is reported as a `DoubleFree`.
- Slices are only known to be empty if they are a constant (`&.{}`) or derived from
  one. Other lengths are not tracked, so `free` of a constant that becomes empty by
  slicing (`"abc"[0..n]` with `n` zero at runtime) is reported.
- A state that only one branch leaves behind can be missed after the merge: memory that
  is allocated in one branch and never freed, and memory that is freed in one branch and
  then again after it.

### Early Returns And Globals

- What a function did to globals before an early return is ignored if the function also
  returns at its end. After `fn init() void { global = create() catch return; }`,
  `global` counts as set. Functions that return only from nested blocks merge those
  paths, without the ones that return an error if others succeed.
- What a function did through a pointer argument is merged from all paths. After
  `try init(&value)`, a value that is only left undefined on the error path is reported.

### Union Variants

- An `if` on the tag doesn't narrow the union for the code after it. After
  `if (value != .int) return;`, `value.int` is reported if the union could hold
  another variant. The compiler's own safety checks look the same, so narrowing there
  would hide real errors.
- If a function returns only from nested blocks, the variant from before the call still
  counts as possible, even if every path replaces it.

### Known Nulls

- Code that only runs if a known null has a value isn't analyzed, so errors in it are missed.
- `orelse return error.Failed` only skips the code after it if nothing can stand in for the value, e.g. in a
  list.
- If a called function always exits the program, the code after the call is still analyzed if the function
  contains `try`, turns runtime safety off, or is called through a function pointer. If it should have
  returned a pointer to a struct, that code can stop the analyzer with a panic. The same happens if
  every case of a labeled `switch` with `continue` exits the program or calls a function that does.
- If branches store different functions in a function pointer, only one of them is analyzed.
- An allocation made before a loop that only ends by exiting the program is reported as a leak, even if
  the loop frees it first.
- `try` with a function that always fails is reported as an unwrap of an error.
- A function that stores a new allocation in a global and also returns it gives a false leak, unless its
  only return is in a branch.
- Unwrapping a known null isn't reported if the code only uses a part of the value, like
  `last.next.?.value`.
- If another thread, or a C function that wasn't passed a pointer to it, sets a null
  optional such as a global, errors in the code for the non-null case are missed.
  The same goes for the null case of an optional that was set from a pointer that can't
  be null.
- A null returned from a function that can also return an error is not known to be null.
- Atomic operations make every optional pointer that was known to be null unknown, because
  CLR doesn't see which one they write. Unwrapping one of them afterwards is reported.

### Arrays Filled by a Loop

The elements of an array of numbers share one state. After a loop that sets the elements of an undefined
array, CLR takes the array for defined only if it can prove that the loop sets all of them. Reading the array is
reported as a use of undefined memory otherwise, also if the code is correct. The proof needs all of this:

- The number of runs is a constant that isn't 0, and the loop counts from 0 in steps of 1, like `for (&array) |*x|` or
  `for (0..array.len) |i|`. Loops over a slice whose length isn't a constant aren't proven.
- Every write in the loop goes to a variable that isn't an array, or to an array element with the counter as
  its index, where the array has as many elements as there are runs. `@memset`, `@memcpy`, atomic
  operations and assembly in the loop rule it out. `try` is only allowed if an error returns from the function and
  the array is a variable of that function.
- Nothing ends the loop early or skips a part of a run: no `break`, `continue` or `return`.
- Functions called in the loop only get numbers, pointers to constants without pointers in them, and pointers to
  single numbers that the loop sets as a whole, or to structs that only consist of these.
- If the array comes from an argument, the caller passes a pointer to a whole variable. An array in memory on
  the heap, in a global, or behind a pointer that the caller keeps in a variable isn't proven.

This is only done for loops that go over an array. A plain variable that is only set in a loop is reported when it is
used after the loop, also if the loop certainly runs, like `while (i < 10)` from 0.

Setting a single element outside of a loop, like `array[0] = 1;`, makes the whole array count as defined, so later
uses of the other elements are missed.

### Buffers Filled by a Function

If a function only fills a buffer when it succeeds, CLR has to see that the caller checks this. It does for a result
of `true` or `false` that is checked by the next condition, like `if (!read(&buffer)) return;` or
`if (!read(&buffer) or buffer[0] != 1) return;`. These are reported although they are correct:

- a check that comes after other branches, or behind another condition: `if (other or !read(&buffer)) return;`
- a function that says how much it filled, e.g. by returning a length or the filled part
- a flag that another part of the program sets when the buffer is filled

If a loop filled a part of a number array, CLR doesn't know which part. Reading it is reported as a "possible error",
whether the code only reads what was filled or more than that. The check goes on after it, but fails at the end.

If a struct is read through a cast to a pointer to several values, like `[*]const i32`, undefined fields aren't reported.

`@memset(buffer, undefined)` counts as setting the buffer, so a later use of it is usually missed.

### Memory that Only Some Paths Free

If one branch frees something, using or freeing it later is reported. CLR doesn't connect conditions, so correct code
like `if (c) destroy(p); if (!c) destroy(p);` is reported too. If a function frees an argument only on a path that returns early,
its caller isn't told, and a later use or free is missed.
Entries of a HashMap are left out, because CLR doesn't track which entry a loop is at.

### Memory that Only a Variable Holds

If a called function allocated the memory of a variable, like `list.append()` does for a list, CLR only checks at the normal end
of the function that it is freed. A leak by an early return is missed, because CLR can't tell if the call failed on that path.

A list in an arena that the function got from its caller isn't reported. For memory that the function allocates from it
directly, an arena leak is still reported, although it is freed with the arena.

If the code ends with `std.process.exit`, memory that isn't freed before is reported as a leak.

Freeing what the items of a list own is reported as a double free although it is correct, if the loop isn't a `for` over
the slice: `while (list.pop()) |item|` and `for (0..list.items.len) |i|`. The same goes for an item that is freed because
it couldn't be added, like in `list.append(gpa, item) catch { gpa.free(item); return; }`: CLR doesn't follow the error path
of the `try` in `append`, so it takes the item for added.

Freeing memory twice is fine if the slice is empty the second time. CLR knows this if the code sets the `len` of a slice to 0 after
freeing it, like `list.clearAndFree()` does. It doesn't if the length is kept in another variable, like in `ptr[0..n]`.
A use of the old memory through the `ptr` of such an emptied slice is missed.

### Allocations in Optionals

A leak of an allocation that only an optional holds is reported. If a called function put it there and the code then
returns early without freeing it, the leak is missed, because CLR can't tell if the function failed on that path.
The end of the function is still checked.

A false leak is reported if a loop sets the optional only for some value, like `if (i == 1) p = create() catch return 1;`,
and returns early without freeing it. CLR doesn't connect the value with the optional, so it takes `p` to be possibly set by
an earlier run. Freeing it with `defer` avoids the report.

### Exported Functions

CLR checks every function that the program exports, such as `export fn`, with a caller that it doesn't know. It assumes
this about what the function gets, what C functions return, and what is in globals:

| Type | Assumption |
|---|---|
| Numbers, enums and other plain values | any value that is set |
| `*T`, `*const T` | points to one value of its own that is set |
| `[*c]T` | never null, length unknown |
| `[*]T`, `[*:0]T` | length unknown |
| `?*T` and other optionals | can be null, so using one without a check is reported |
| Pointers to `anyopaque` | valid. The first cast tells what they point to |
| Unions | any variant can be active |

Globals can also hold anything that another call left there. But `.?` on a global optional, or on a field or element of
a global, is taken to be correct, because another function usually has to set it first and CLR doesn't know the order of
the calls. Memory that is returned, or stored in a global or an argument, isn't a leak, and a function can free what it
gets as an argument. So these are missed:

- Mistakes of the C code, such as passing null to `[*c]T`, a wrong length, or memory that is too short.
- Mistakes in the order of calls, such as using something before the function that creates it was called, or after
  the one that frees it. This includes `.?` on a global that is still null, unless the same function set it to null.
  What a pointer in a global leads to is checked, so `global.?.next.?` is reported for `next`.
- Arguments that point to the same memory, or to a global.
- Casting an optional directly to a pointer that can't be null, as in `const p: *T = @ptrCast(malloc(n));`.
- Indexing a C pointer to a single constant or global. CLR can't tell it from one to an array. If the index is
  constant too, the analyzer stops.

Only for exported functions, CLR also

- accepts hand-written null checks such as `if (p == null) return;`. After a condition with several checks, like
  `a == null or b == null`, it reports nothing about unwrapping these optionals.
- checks `x.?.field` and a `.?` inside of a branch.
- assumes that C functions write to what their arguments point to.
- supports variables of C code (`extern var`). In other programs, using one stops the analyzer.

If there is also a `main`, it is checked as before, in addition to the exported functions. A function that takes longer
than 120 seconds, or that uses something CLR doesn't support, is listed as one that it can't check, and the others are
still checked. Any of these outcomes makes the analyzer exit with 1.

### Recursion

A function that calls itself, directly or through others, is only followed for three levels if nothing is known
about when the recursion ends. Without that limit, it would never stop, because both branches of an unknown
condition are checked. Deeper levels are assumed to do nothing new, so these aren't found:

- errors that need more than three levels, e.g. a double free by the first and the fifth one
- what a deeper level leaves behind, if it differs from what the first three do

If something is known at each level, like the next node of a list that the program built, CLR goes on: without a
limit if every condition is known, and for 200 calls in total otherwise.

If none of the levels that are followed returns, CLR prints `WARNING: no end found for the recursion of ...` and
doesn't check the code after the call.

### Known Values

CLR knows the value of an integer or boolean in a field of a struct variable, like the position of an
iterator, if it was set to a constant or computed from known values. Only the branch or `switch` case that
runs is analyzed then. Everything else can have any value, so both branches are analyzed:

- Variables that aren't fields, globals, array elements, memory on the heap, fields of packed structs, and what
  optionals and unions hold. A loop like `while (!done)` with a variable `done` is followed as if it
  could end at any time.
- Enums, floats, and integers that don't fit an `i64`.
- What a function returns if it returns a constant, like `fn isEnabled() bool { return true; }`.
- Fields of a variable that is set to a struct whose fields are all constants, like
  `var it = Range{ .start = 0, .end = 4 };`.
- The result of `*`, `/`, `%`, `+%`, `+|`, `&`, `|`, shifts, `@truncate`, `@min` and `@max`.
- A field after its address was cast to another type, passed to a C function, or stored in a global or on the heap.
- Every field after an atomic operation, inline assembly, a call to a C function, or a call through a function
  pointer that can be several functions.
- Every field from the ninth run of a loop on. An iterator that yields more than seven allocations from its
  own fields is reported as a double free, because the run that finds its end counts too. For a labeled
  `switch` with `continue` it is eight runs per case.
- `switch` with more than 16 cases.

If another thread changes a field that no pointer cast, atomic operation or C function gives away, errors in the
code that CLR takes for unreachable are missed.

### File descriptors

- The two descriptors that `pipe` returns are not tracked: they are elements of one
  array, and array elements share one state.
- A slice of a single item (`(&x)[0..1]`) is reported as pointer arithmetic.

### Aliasing safety

A strategy for aliasing safety is under consideration and the model for it
is currently being designed.

### Allocator-wide deinit invalidation

When an allocator's backing datastructure (we'll call it "allocator" in this
section) has its `deinit` called and frees all of its outstanding allocations at
once, every allocation made through that allocator should become invalid, and
later use of any of them should be reported as use-after-deinit. CLR currently
models this only for `ArenaAllocator`: deinitializing the arena marks its
allocations invalidated and detects use-after-deinit and double-deinit against
them.

The same lifecycle applies to other allocators whose `deinit` invalidates
outstanding memory (for example `GeneralPurposeAllocator`, or a user allocator
with the same contract). These are not yet given the arena treatment, so
use-after-deinit through a non-arena allocator is not currently caught. The gap
is generalizing the arena-specific deinit-invalidation model to any allocator
that owns and releases its allocations on `deinit`.

Nested allocators — an allocator whose memory comes from another allocator —
fall out of the same generalization and still need targeted coverage.

### `intcast`

`intcast` is not implemented yet.

### Global arrays and constant tables

Elements of a global array are tracked like those of a local one, also through constant addresses
and slices such as `&slots[3]` and `slots[1..3]`. The same limits apply. For example, using a slice
that doesn't start with the first element merges all elements, so `fill(slots[1..3])` is reported as
a leak, and freeing an array in two parts as a double free. These don't work yet:

- A pointer in a global is linked to the global that it starts with, also inside of a struct, tuple,
  array, optional or error union. The payload of a union isn't linked: it refers to a value of its
  own. So does one pointer of each circle, for example `prev` or `next` of doubly linked nodes, so errors
  through it are missed, and a pointer inside of a constant, like `const cursor: Cursor = .{ .at = &slot };`.
- If a struct has two fields of the same struct type that holds pointers, using the second one stops
  the analyzer with a panic. This isn't limited to globals: only the first is described in the type.
- `var node: ?*Node = &first;` in a function doesn't refer to the global `first`. Reading undefined
  memory through it is missed, and if `Node` contains pointers to itself, using it can stop the
  analyzer with a panic.
- A global struct with a union in it stops the analyzer with a panic.
- `@fieldParentPtr` on a field of a struct in a long global array, like `&holders[30].item`, panics
  as not implemented, because such an address can be any of several tracked elements.
- A function that is called through a global function pointer isn't analyzed, so errors in it are
  missed. If it replaces a null in a global, unwrapping that afterwards is reported.
- A global slice that doesn't start with the first element, like `var part: []*u8 = slots[1..3];`,
  merges all elements from the start of the program.
- `@memcpy` from a constant string to a constant part of an array stops the analyzer with a panic.

A constant table is made anew from its type for each access. So CLR doesn't see
which entry it is, nor what its entries refer to: what is stored through a table of pointers to
globals doesn't reach these globals, and an allocation stored that way is reported as a leak.
A function that is called through a table isn't analyzed.

### `.recursive` type placeholder

The `.recursive` type placeholder is not fully implemented. It bounds generated
type descriptions, but codegen emits it both for genuine recursive back-edges and
for already-expanded sibling aggregates, and operations that need the full field
shape of a `.recursive`-collapsed type can fail analysis. For example, these cause a panic:
`node.next.?.next.?.value` if the nodes are constants, and `node.next.?` if `next` is null.

An array literal made of structs that lead back to their own type, like `[2]Node{ a.*, b.* }`, describes what the
structs point to again. If that is allocated, a leak is reported even though it is freed.

If C memory is cast to another struct than before, the new pointer gets a target of its own. So CLR doesn't see that
freeing or writing through one of these pointers also affects the other.

A pointer that is read from an array with an unknown index can lead to several targets. What is written through it is
only possibly in each of them, also when it is read back through the same pointer. So `.?` is reported in
`const state = states[i] orelse return; state.config = load() orelse return; use(state.config.?);`.

Values that refer to each other, like the nodes of a ring, no longer stop the analyzer in any tested program. But some
analyses still follow pointers without remembering where they have been, so an untested case may.

A list that comes from C code is described node by node. In nested loops that go through lists and move nodes between
them, the description grows with each merge, so the function can take longer than the limit of 120 seconds.

### Indirect Function Calls

Function pointer refinements can track possible target functions, and indirect
calls can dispatch through known targets with merged results. Limitations remain:

- vtable-style virtual dispatch is not resolved;
- runtime-computed targets may be unknown;
- function pointers loaded from complex data structures may lose precision;
- merging multiple possible targets can produce false positives when only one
  target is feasible at runtime.

### Call-stack metadata (`ret_addr`, `stack_trace_frames`)

These produce call-stack metadata rather than program data and are currently
unimplemented. That is harmless as long as nothing consumes the result,
but stack-trace-reporting code that reads `@returnAddress()` or walks a
`StackTrace`'s frames will crash the analyzer (these are generally rare,
most programs rely on zig's default stacktrace handling).

### Flagging unsafe code

CLR cannot prove every construct safe, and some operations are inherently
unsafe or unmodeled (for example `ptr_add` and other pointer arithmetic). Rather
than silently pass or hard-error on these, CLR should recognize such patterns and
emit a list of source locations that warrant manual review — a "please check
these" report rather than a proof obligation. This surfacing mechanism is not yet
implemented.

## Memory Safety And Provenance Model (not Rust's)

CLR does track memory safety, but it does not use Rust's ownership model to do
it. The distinction matters for understanding what CLR proves and what it does
not.

Rust enforces safety by ownership: every allocation has exactly one owner at a
time, moving a value transfers that ownership, and the borrow checker forbids
aliasing that could outlive or conflict with the owner. Safety follows from the
rule that there is only ever one path responsible for freeing a value.

CLR instead tracks *provenance*: it follows where a value came from and what
allocation it ultimately refers to, and attaches safety state information to that 
underlying allocation. Multiple values or paths may legitimately refer to the same
allocation. Safety follows from the state of the allocation itself: once any path
frees it, the allocation is considered freed everywhere, and subsequent use or a
second free through any alias is reported.

The practical consequences of choosing provenance over ownership:

- CLR does not reject aliasing or shared references the way a borrow checker
  does; several bindings pointing at one allocation is normal and analyzable.
- CLR does not model move semantics. Nothing is "consumed" by being passed or
  assigned; the allocation simply retains its safety state.
- Because there is no single owner, CLR reasons about the allocation's lifecycle
  (allocated → used → freed) rather than about who is permitted to free it.

In the CLR model, aliasing *safety*, proving that concurrent or overlapping 
aliases do not violate each other's assumptions, is a separate concern from 
allocation lifecycle safety and is not modeled yet, though it is planned.

### Interprocedural Allocation Safety

CLR analyzes across function calls by triggering an analysis pass of the callee
as part of analyzing the caller: arguments are passed in with their current
provenance, the callee's body is analyzed against the same shared state, and both
the returned value's provenance and any mutations made through pointer arguments
flow back to the caller. This lets CLR follow an allocation created in one
function and freed in another, or returned to its caller, without special
annotations.  Notably, it does not build the machinery a classical whole-program 
analyzer would use, such as per-function summaries, a computed call-graph ordering, 
or context-sensitive value tracking across many call sites.

### Global Allocation Leak Detection

Allocations reachable from globals are exempt from normal leak detection outside
the entrypoint. At the entrypoint, CLR also checks allocations stored through
global entities before program exit.

This avoids false positives for intentionally program-lifetime allocations inside
library-style functions, but it also means memory allocated into a global from a
non-entrypoint function and never freed may not be reported there as a leak.

## Deliberate Non-Goals Or Coarse Models

### Custom Allocator Protocols

CLR recognizes standard `std.mem.Allocator`-style allocation operations. Custom
allocator protocols that do not follow those patterns are not tracked. For
example, raw calls to C's `malloc`/`free` are not tracked, and memory obtained
directly from the operating system via syscalls (for example `mmap`ing a page, or
otherwise asking the OS for memory) is not tracked either. Idiomatic Zig routes
allocation through the `std.mem.Allocator` interface, and CLR intentionally only
follows memory that flows through it.

### Per-Element Region Tracking

Most arrays and slices use a uniform region model: all elements share one
refinement state. Setting any element can mark the whole region defined; if the
region is undefined, accessing any element can report undefined.

This is deliberate. Per-element tracking would require one refinement per
element and does not scale to large arrays or slices. This may cause some
problems if Zig's stdlib (or user code) uses an array instead of a tuple.
For example, Zig's stdlib generates stdout/stdin as a pair using an array.

Arrays that hold pointers are the exception, and so are heap slices of pointers from
`alloc`. The elements of short ones, with a constant length of 1 to 16, are tracked
separately while they are accessed with constant indices, or with the counter of a loop
that is run exactly (see "Counted Loops"). An index that is only known at runtime refers to
all of them, so freeing through it counts as freeing every element.

For longer ones, and for a runtime length, CLR keeps three elements: the first, the second
and one that stands for all others. This has some consequences:

- A constant index of 2 or more refers to all elements, like an unknown one. So after
  `destroy(items[5])`, a leak of the others is missed. Storing to two such elements and
  freeing both is reported as a double free.
- CLR assumes that the array isn't empty. If a variable is only set in a loop over it and is
  used after the loop, that isn't reported.
- A part of such an array that has three or more elements, like `items[0..n]`, has an unknown
  length, so freeing its elements in a loop is reported as a double free. That includes
  `errdefer for (items[0..done])` after a partly filled slice.

Freeing the elements after `realloc` or `dupe` of a slice of pointers is reported as an
error. So is storing a pointer to one slot of an array of null pointers with an index that
isn't known, and freeing it. See `ARRAY_ELEMENTS_PROPOSAL.md`.

### Bounds Checking

CLR does not perform array, slice, or pointer bounds checking. Zig's runtime
safety checks and the compiler's own semantics cover some of this space, but CLR
does not model it independently.

### Manual Null-Check Narrowing

CLR narrows optional null-safety only through the structural forms Zig generates —
`if (opt) |x|` capture and the `.?` unwrap (`is_non_null` guard plus
`optional_payload`). It deliberately does not recognize hand-written guards that
prove non-nullness some other way, such as `if (opt != null) { use opt.? } else
@panic()`. These patterns can produce a conservative unchecked-unwrap result. Use
the idiomatic capture/`.?` forms, or an eventual declaration, to express the
invariant instead. Exported functions are an exception, because C pointers are
usually checked that way. See "Exported Functions".

### Derived Pointers And Pointer Arithmetic

Derived pointers — those produced by `ptr_add`/`ptr_sub`, slice extraction, or
field access — are deliberately treated as unsafe to free. They carry a
`root_gid` back to their parent allocation, and free/destroy through a derived
pointer is rejected by design; CLR does not attempt to prove that arithmetic has
returned a pointer to its allocation base. This is a choice, not a missing
feature: an explicit retag mechanism (or a narrow internal stdlib override) could
re-establish base-allocation provenance in the future, but absent that, derived
frees stay illegal.

Pointer arithmetic must operate on a pointer-to-region; non-pointer and
single-item pointer inputs fail loudly with a clear analysis error. CLR does not
perform pointer arithmetic bounds checking and does not prove that a derived
pointer remains within its region.

### Alignment-Cast Lowering

`@ptrCast(@alignCast(...))` lowers into AIR that bitcasts a pointer to an
address-like scalar, masks low bits, and branches on the alignment check. Current
analyses can misinterpret that sequence as ordinary pointer/int dataflow.

CLR deliberately does not model this. The compiler already prevents almost every
way an alignment-cast error could actually occur, and tracking the guard properly
would require carrying pointer provenance through integer values — a
types-through-pointers model, potentially with modular tagging of integers — that
CLR intentionally does not implement (see the "Inst Type Tracking" non-goal in
`CLAUDE.md`). The residual risk is narrow enough to leave unmodeled rather than
build that machinery.

### Integer Overflow

Potential integer overflow in arithmetic operations is not detected.

### Threading And Concurrency

Race conditions, data races, and other concurrency hazards are not tracked. CLR
currently assumes single-threaded execution for analysis purposes.

### Const-Correctness

General const-correctness is handled by Zig. CLR may still (unlikely) need to be 
careful that `@constCast` does not erase safety-relevant dataflow, but it does not 
have a const checker.

### Error Value Propagation

CLR does not try to detect whether errors are handled idiomatically. Zig's error
handling system already enforces explicit propagation or handling at compile
time.

### Exhaustive Switch Coverage

Zig requires exhaustive switches over enums and tagged unions at compile time.
CLR tracks state across switch branches; it does not need to validate missing
cases.
