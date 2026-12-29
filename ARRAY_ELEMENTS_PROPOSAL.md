# Tracking Array Elements

## Status

Steps 1 to 5 are implemented. All type changes are approved and made. The tables below show the state before step 2.

Step 1 needed one more type change, which was approved later: the state
`proven_non_null` in `NullSafety`. The existing `non_null` is also set by stores
and HashMap iterators for values that may be null, so `cond_br` can't skip the
null branch because of it. Codegen now emits `wrap_optional` for a pointer that
can't be null, and `bitcast` for C pointers and everything it isn't sure about.

A `null` in an array literal is still not recorded as null, so
`[_]?*u8{ p, null }` is reported wrongly when both elements are checked.

What differs from the design below:

- An unknown index doesn't collapse the array. A read or a pointer refers to all
  elements, and a store adds its pointer to every element.
- A collapsed array keeps its fields, which are then all the same entity.
- `@memcpy` and `@memmove` always collapse both sides.
- `@memset` with a pointer doesn't record the pointer yet. Reading an element
  after it reports UseBeforeAssign, as before.
- Arrays whose elements contain unions, function pointers, allocators, HashMaps
  or packed structs stay uniform.
- A sweep doesn't use the rule of the HashMap iterators. A tracked array has at most
  16 elements, so the loop is run exactly instead: run `i` uses element `i`, and the
  exit is taken after the last run. With the rule, freeing one element and leaving the
  loop would have counted as freeing all of them.
- The recorded progress (change 4) is only the number of the current run.
- A sweep over a slice needs its length at runtime. `PointerInfo.len` holds it, which was
  approved later. It is null if the length is unknown, and the loop then runs as before.
- A pointer to the first elements of an array keeps the elements separate.
- `allocator.alloc(T, n)` with a constant `n` of at most 16 returns a tracked array, so
  heap slices use the same rules as arrays and don't need a sweep over a shared element.

This proposal revises a documented decision. `LIMITATIONS.md` ("Per-Element
Region Tracking") lists per-element tracking as a deliberate non-goal, because
one refinement per element does not scale. The proposal keeps the uniform model
for large arrays, for arrays of unknown length and for arrays without pointers.
It tracks elements only for short arrays that hold pointers.

## Problem

All elements of an array share one refinement. The index is dropped in
`src/codegen.zig` and never reaches `lib/`. Three things go wrong:

1. **Elements are confused.** After `a[0] = p; a[1] = q;` the array only
   remembers `q`, so `p` is reported as leaked.
2. **Loops revisit the same element.** CLR runs a loop body until the state
   repeats. In `for (a) |p| destroy(p)` the second run frees the same memory
   again. This is reported as a double free even when `a` has one element.
   The same happens in reverse when a loop fills an array: each store appears
   to overwrite the previous allocation, which is reported as leaked.
3. **Pointers in array literals are not recorded.** Freeing an element of
   `[_]*u8{ p, q }` fails with `InvalidReallocInput` and no message.

## Measurements

Small programs, run with Zig 0.17.1 at commit `1c1cc6b`. "Tuple" is the same
program with a tuple, which CLR already tracks field by field. "Step" is the
step below that should give the right answer.

### Correct programs (should pass)

| Program | Array today | Tuple today | Step |
|---|---|---|---|
| literal, free `a[0]` and `a[1]` | InvalidReallocInput | passes | 2 |
| store both, free by index | MemoryLeak | passes | 2 |
| store and free one after the other | passes | - | - |
| `std.mem.swap`, then free both | InvalidReallocInput | - | 2, unproven |
| literal, free in `for` | MemoryLeak | passes (`inline for`) | 3 |
| store both, free in `for` | MemoryLeak | - | 3 |
| free in `while (i < a.len)` | InvalidReallocInput | - | 3 |
| free in a function taking a slice | InvalidReallocInput | passes | 3 |
| literal with a null, `if (o) \|p\|` | MemoryLeak | MemoryLeak | 3 and step 1, unproven |
| fill `[4]*u8` in `for`, free in `for` | MemoryLeak | - | 4 |
| same with `alloc(*u8, 4)` | MemoryLeak | - | 4 |
| same with a runtime length | MemoryLeak | - | 4 |
| same with `[][]u8` | MemoryLeak | - | 4 |
| free `a[0]`, then `for (a[1..])` | InvalidReallocInput | - | later |
| array of structs holding a pointer | FreeStackMemory | panics | not covered |
| `std.ArrayList(*u8)` | FreeGlobalMemory | - | not covered |
| set one `u8` element, read it | passes | passes | - |

Today 2 of these 17 correct programs pass.

### Wrong programs (should be reported)

| Program | Array today | Expected | Step |
|---|---|---|---|
| free only `a[0]` | InvalidReallocInput | MemoryLeak | 2 |
| store both, free only `a[1]` | MemoryLeak | MemoryLeak | 2 |
| free `a[0]` twice | InvalidReallocInput | DoubleFree | 2 |
| read `a[0].*` after freeing it | InvalidReallocInput | UseAfterFree | 2 |
| overwrite `a[0]` without freeing it | MemoryLeak | MemoryLeak | 2 |
| free `a[0]` in every loop run | InvalidReallocInput | DoubleFree | 2 |
| two `for` loops that both free | MemoryLeak | DoubleFree | 3 |
| free twice in one loop run | MemoryLeak | DoubleFree | 3 |
| same pointer stored twice, free in `for` | MemoryLeak | DoubleFree | 3 |
| fill in `for`, never free | MemoryLeak | MemoryLeak | 4 |
| set `a[0]` of `[2]u8`, read `a[1]` | **not reported** | UseBeforeAssign | not covered |

Most of these fail today only because the correct version fails too. The error
is usually the wrong one.

### The failing integration tests

Array elements alone will not turn any of the three remaining iterator tests
green:

| Test | Also needs |
|---|---|
| `optional iterator cleans nullable slice items` | step 1 and known `bool` values (`yielded`) |
| `optional iterator cleans each yielded allocation` | known integers (`index`); it has no array |
| `splitScalar traversal cleans nullable pointer groups` | step 1, and probably a stdlib override, as for HashMap |

The benefit is in ordinary programs that keep pointers in arrays.

## Options

**A. Remember only which pointers an array holds.** Store them as a
`pointer_union`. This needs no new types. But freeing `a[0]` then frees every
candidate, so freeing `a[1]` is a false double free, and freeing only `a[0]`
hides a real leak. Rejected.

**B. One refinement per element, constant indices only.** Exact, but a `for`
loop uses a runtime index, so all loops would still fail. Not enough alone.

**C. B, plus a rule for loops that visit every element once.** Recommended.
CLR already does this for HashMap iterators. There, freeing in a loop passes,
and freeing twice, looping twice and storing the same pointer twice are all
reported as double frees. A map with a null value still gives a false leak, so
optionals are not solved by this rule alone.

## Recommended design

### Which arrays are tracked

An array gets separate elements if all of these hold:

- its length is known at compile time;
- the length is at most 16;
- its element type contains a pointer.

Everything else keeps the uniform model, so byte buffers cost nothing extra.

The limit is a proposal. A tuple of pointers used in a loop took this long to
analyze (whole run of the analyzer, one measurement each):

| Fields | 2 | 8 | 16 | 32 |
|---|---|---|---|---|
| Seconds | 0.016 | 0.025 | 0.036 | 0.075 |

Step 3, as CPU time of the analyzer in a debug build: a loop that frees 16 elements takes
0.1 seconds, two nested loops over 16 elements take 1.4, and 2.2 with two branches in
the inner loop.

### How elements are stored

A tracked array is a `Struct` refinement with one field per element and a flag
`is_array`. The tuple column above shows that `Struct` already gives the right
answer for constant indices. Copying, hashing, branch merges, leak detection and
null tracking work on struct fields today.

Two alternatives were considered:

- **A new `Refinement` case.** The `testValid` functions for memory, file
  descriptors and `@fieldParentPtr` list every case, so they would have to be
  edited. They are immutable.
- **A side table from the array to its elements, next to the shared element.**
  Everything would exist twice, and code that writes only the shared element
  would leave the table out of date.

The cost of using `Struct`: code that expects an array checks for
`.region` multiplicity, and would panic or treat the array as a single value. The
checks are in `hasRegionAccess`, `ArrayElemVal`, `PtrElemPtr`, `ArrayToSlice` and a
few places in `memory_safety`, `undefined_safety` and `null_safety`. Step 2 starts
by going through them. A missed place should panic, not guess.

### Index kinds

Codegen classifies each index:

- **constant**: use exactly that element.
- **sweep**: the index is a loop counter. It starts at 0, is raised by 1 exactly
  once per run and is stored nowhere else, and the loop ends at the length of
  this same array or slice. All `for` loops inspected have this form: over an
  array, over a slice, by pointer, with an index and over two arrays. A `while`
  loop counts only if codegen can prove all of it.
- **unknown**: anything else.

### Constant index

Reads, stores and frees touch one element. A store replaces that element only.

### Sweep

The rule is the one HashMap iterators use:

1. In the first run, the element stands for every element. A `pointer_union`
   holds all of them. Freeing it frees all of them.
2. In later runs the element is one that was not visited yet. Memory freed by
   an earlier run is replaced by an unfreed copy.
3. Within one run, the same index gives the same element, so freeing it twice
   is a double free.
4. If two elements hold the same pointer, that pointer is not replaced, so the
   second free is reported.
5. A new loop starts again at rule 1. It sees the freed memory, so a second
   freeing loop is reported.
6. A path that leaves the loop before the first run is ignored when the length
   is known and not 0, because it cannot happen.

The progress belongs to the loop, not to the array. It records whether this is
the first run and which arrays were already read in this run. It is created when
the loop is entered, advanced by `repeat` and dropped when the loop ends:

- A second loop over the same array starts fresh, so rule 5 holds.
- An inner loop starts fresh in every run of the outer loop. An inner loop that
  frees every element is reported in the second outer run.
- A loop over two arrays tracks each array separately.

The progress has to be part of the state that is cloned and hashed. If only one
branch read the array in a run, the merge treats it as read. That can cause a
false double free, but does not hide one.

This does not bring back the one-pass loop removed in `7ee8cee`. The body still
runs until the state repeats.

### Unknown index

A read gives a `pointer_union` of all elements. A free frees every candidate,
as decided in `HASHMAP_PROPOSAL.md`. A store adds the new pointer as a candidate
to every element and removes nothing. For `i` and `j` unknown, freeing `a[i]`
and then `a[j]` is therefore reported as a double free even if they differ.

### Long arrays and runtime lengths

The first version of this proposal applied the sweep rule to the one shared element. That
is replaced by "Sampled arrays" below. With one element, freeing one would count as
freeing all of them, so real leaks would be missed.

### Other operations

| Operation | Effect |
|---|---|
| array literal | record every element |
| copy, call argument, return | copy the elements |
| `a[0..]`, `&a` | same elements |
| `a[1..]`, pointer arithmetic | all indices become unknown in the first version |
| `@memset` | every element gets the value |
| `@memcpy`, `@memmove` | copy element by element if both sides are whole arrays of equal length, else collapse |
| branch merge | merge element by element, as for struct fields |
| anything not listed | collapse |

**Collapse** turns the elements back into one shared element holding a
`pointer_union` of everything they pointed to. No pointer is dropped, so leaks
can still be found.

Null tracking currently gives up on values in a region. With a constant index it
can treat the element like a struct field. For the other indices it stays as is.

## Sampled arrays (step 5)

This covers arrays of pointers with more than 16 elements, and `alloc(T, n)` if `n` is
only known at runtime. "Today" means before step 5, when filling one in a loop was reported
as a leak.

What differs from the design below:

- The third run isn't number 2 but has a number of its own (`Refinements.rest_run`). Otherwise
  `for (0..3) |i| destroy(items[i])` would free the element that stands for the rest.
- `items[0..2]` keeps its length, because both elements have an entity. Only parts with three
  or more elements have an unknown length.
- If a loop also indexes another sampled array, that one has to be proven equally long. For
  two slices, codegen looks for the check that Zig makes before `for (a, b)`.
- A pointer to a part, like `*[20]T` to an array of 30, merges the elements.
- A long array literal is created with all its elements, which are then merged into three.

### Idea

CLR keeps three elements for such an array, whatever its length:

| Element | Stands for | Used by |
|---|---|---|
| 0 | `items[0]` | constant index 0, first run |
| 1 | `items[1]` | constant index 1, second run |
| rest | everything after that | third run only |

A loop over the whole array has three runs and uses each element once. Everything else
stays as it is for tracked arrays: leaks, double frees and merges need no new rules.

- A constant index of 2 or more, and an index that isn't known, refer to all elements.
- A loop is only run this way if codegen proves that it covers the whole array: the number
  of runs is the length of the array type, or the length of the slice that is indexed.
- A part of the array, such as `items[0..2]` or `items[0..n]`, has an unknown length. It
  must not have three elements as well, or freeing it would count as freeing the rest.
- Freeing or returning the slice, struct fields, globals and calls work as in step 4.

### Why three elements

These programs were run at commit `2d4222f` with a constant length of 2 and 3, where CLR
tracks every element. That shows what a sample of that size would report. "Today" is a
runtime length of 30. In a sample, freeing the part `items[0..2]` in a loop would be reported
as a DoubleFree instead of the MemoryLeak shown for 3, because its length is unknown.

| Program | Right answer | Today | 2 | 3 |
|---|---|---|---|---|
| fill, free | passes | MemoryLeak | passes | passes |
| fill, read, free | passes | MemoryLeak | passes | passes |
| two slices in one loop | passes | MemoryLeak | passes | passes |
| fill, free only the slice | MemoryLeak | MemoryLeak, wrong place | MemoryLeak | MemoryLeak |
| free only `items[0]` | MemoryLeak | MemoryLeak, wrong place | MemoryLeak | MemoryLeak |
| `break` or `continue` before freeing | MemoryLeak | MemoryLeak, wrong place | MemoryLeak | MemoryLeak |
| fill twice | MemoryLeak | MemoryLeak | MemoryLeak | MemoryLeak |
| free all twice | DoubleFree | MemoryLeak | DoubleFree | DoubleFree |
| use after free | UseAfterFree | MemoryLeak | UseAfterFree | UseAfterFree |
| the same pointer in every element | DoubleFree | InvalidReallocInput | DoubleFree | DoubleFree |
| free only `items[0..2]` | MemoryLeak | MemoryLeak, wrong place | **passes** | MemoryLeak |
| free only `items[0]` and `items[1]` | MemoryLeak | MemoryLeak, wrong place | **passes** | MemoryLeak |

With two elements, the last two leaks would be missed. The rest element prevents that,
because no constant index refers to it alone. One element would miss even more.

### What would be missed

- **Length 0.** CLR would assume that a loop over the array runs. Example: a variable that
  only the loop sets is used after it. A run with no elements can't simply be added,
  because then the filling loop could run while the freeing loop doesn't, which is a
  false leak.
- **Freeing through an unknown index** counts as freeing all elements, as for short arrays.
- Errors that need more than three elements to happen.

The first one is new: today both ways of leaving the loop are considered. It only affects
arrays of pointers.

### What would still be a false error

These fail at a constant length too, so a sample doesn't help:

- a loop that runs backwards (DoubleFree);
- `errdefer for (items[0..done])`, the usual cleanup after a partly filled slice
  (InvalidReallocInput);
- replacing an element while a variable still holds the old pointer (MemoryLeak). The check
  for overwritten allocations doesn't look at other variables;
- `realloc` and `dupe`.

`for (0..n) |i| items[i] = ...` works for an array of `n` elements, and for a heap slice if `n` is
a constant of at most 16. For other heap slices, codegen would have to prove that `n` is the
length given to `alloc`, which it doesn't.

### Type changes

1. **`Type.array` in `lib/core.zig`**: a new field `is_sample: bool = false`. Codegen emits
   it with `len = 3`.
2. **`Refinement.Struct` in `lib/Refinements.zig`**: a new field `is_sample: bool = false`.
   It marks that the last element stands for the rest. Copies, hashes and merges have to
   keep it.

`PointerInfo.len` needs no change. For a sampled array it is 3 if the pointer covers all of
it, and null for any part. The index needs no change either.

### Steps

1. Write the table above as failing tests, with the exact error and line, and add tests
   for the parts `items[0..2]`, `items[0..n]` and `items[1..]`, which must all still fail.
2. Heap slices with a runtime length.
3. Arrays with more than 16 elements.
4. Compare all earlier test programs. No program that is wrong may start to pass, except
   for the cases listed under "What would be missed".

### Alternatives

- **The rule of the HashMap iterators on one shared element.** Freeing one element frees
  all, so the leaks after `break`, `continue` and `items[0]` would be missed.
- **Leave it as it is.** Every program that fills such an array keeps its false error.

## Changes that need approval

1. **`Type` in `lib/core.zig`**: a new case `array` with element type and
   length. Codegen emits the element type once, not `N` times. Repeating a struct
   type would turn the later copies into `.recursive`.
2. **`ArrayElemVal` and `PtrElemPtr` in `lib/tag.zig`**: a new field `index`
   (`constant`, `sweep`, `unknown`). The default `unknown` keeps handwritten
   unit tests compiling.
3. **`Struct` in `lib/Refinements.zig`**: a new field `is_array: bool = false`.
4. **`Refinements`**: a stack with the progress of the loops being run. It is
   needed from step 3 on.

## Steps

Each step starts with failing tests and can be committed alone.

1. **Two fixes without type changes.**
   - `payloadAggregateInit` emits no elements above five, so a tuple of six
     pointers fails with `InvalidReallocInput`.
   - A pointer that becomes an optional is often not remembered as non-null:
     `const o: ?*u8 = p; if (o) |q| destroy(q);` is reported as a leak, without
     any array. This already happened before `1c1cc6b`. The cause is not yet
     known. If the fix needs a type change, it comes back for approval.
2. **Elements and constant indices.** Changes 1 to 3.
3. **Sweeps over tracked elements.** Change 4. Measure the cost for 16 elements.
4. **Heap slices with a short constant length.** Done, without a type change.
5. **Sampled arrays.** Runtime lengths and more than 16 elements.

Every program in the tables becomes an integration test in the step named there.
The wrong programs check the exact error, not only the exit code.

Recording literals before step 2 would be a mistake: with one shared element,
freeing only `a[0]` would free both, and the leak would no longer be reported.

## Remaining wrong answers

- Freeing through an unknown index counts as freeing every element, so a leak of
  the others is missed.
- Storing through an unknown index keeps the old pointers as candidates. Freeing
  one of them elsewhere can then cause a false double free or leak.
- Reading one unset element of a partly set array of plain values, as today.
- Behaviour changes at the limit: 16 elements are told apart, 17 are not.

## Not covered

Found while measuring. Each needs its own fix:

- A struct type used twice in one type becomes `.recursive` and panics in
  `struct_field_ptr` or `struct_field_val`.
- Swapping two owned pointers through a temporary variable reports a leak, also
  without an array.
- `allocator.create([4]u8)` followed by `destroy` reports MethodMismatch.
- Returning `?[2]u8` panics in `ptr_elem_ptr`.
- `std.ArrayList(*u8)` reports `FreeGlobalMemory`, even with one item.
- Allocating and freeing in a loop reports a leak when a helper function does the
  allocation and exits the process on failure (`create(u8) catch exit(1)`). It
  passes without the helper, and with a helper that returns the error.
- `ptr_elem_ptr` panics with "expected pointer to region" for `std.mem.swap` in
  some programs, and for reading an array of two after a `for` loop filled it
  with the same pointer.
- Array lengths and indices are not checked against each other.
